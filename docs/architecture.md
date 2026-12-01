# 架构

## 1. 起点：三个问题，别混成一个问题

这套东西要解决的是三件互相独立的事：

| 问题 | 提问 | 归属 |
|---|---|---|
| 转发 | 这句话该发给哪个上游、用什么协议、算多少钱 | new-api |
| 观测 | 这一次调用到底发生了什么 | Langfuse |
| 记忆 | 我们之前聊过什么，现在该记住什么 | OpenViking |

它们碰巧都围绕"一次 LLM 调用"，但生命周期完全不同：转发是毫秒级、同步、失败必须让调用方知道；观测是秒级、异步、失败无所谓；记忆是天级、批量、失败下次补。

**把它们塞进一个进程，就要为三套完全不同的可靠性要求设计同一套错误处理——这是所有腐化的源头。** 所以边界按"失败后果"切，不按"功能"切。

## 2. 为什么 new-api 不能兼任观测平台

查过源码，`model/log.go` 的 `Log` 结构只有这些字段：

```
Id / UserId / CreatedAt / Type / Content / Username / TokenName
ModelName / Quota / PromptTokens / CompletionTokens / UseTime
IsStream / ChannelId / ChannelName / TokenId / Group / Ip
RequestId / UpstreamRequestId / Other
```

`Content` 是错误文本，`Other` 是计费中间量。**没有 prompt，没有 completion。**

这不是没实现，是设计取舍：网关存正文意味着存所有用户的全部对话，存储与合规成本无法承受。所以"回头查日志"这条路走不通，正文必须在流量经过时截取。

同理，OpenViking 没有 OpenAI 兼容接口（`/v1/*` 全 404），客户端 base_url 不能指向它；它只有自己的会话 API。要让它参与，中间必须有一层翻译。

## 3. 结构

```
┌──────────────┐
│   客户端      │  Claude Code / 任意 OpenAI SDK
└──────┬───────┘
       │ ①同步
       ▼
┌──────────────────────────────────────┐
│ new-api（阿里云 ECS）                  │
│  · 渠道选择 / 协议适配 / 计费 / 重试    │
│  · 埋点：一个 span，包一次调用          │
└──────┬───────────────────────┬───────┘
       │ ②上游                  │ ③异步旁路
       ▼                       ▼
┌──────────────┐      ┌────────────────────┐
│ 上游渠道       │      │ collector（台式机）  │
│ 火山/DeepSeek │      │  · OTLP 接收        │
│ SiliconFlow  │      │  · 语义翻译         │
└──────────────┘      └─────┬────────┬─────┘
                            │        │
                  ④人看的     ▼        ▼   ⑤机器用的
                        ┌────────┐ ┌──────────┐
                        │Langfuse│ │OpenViking│
                        └────────┘ └──────────┘
```

三条通道的隔离要求完全不同：

- **①→②**：同步，必须保证。失败要让调用方知道，走 new-api 原有重试。
- **③**：异步，尽力而为。失败静默，绝不回头影响①②。
- **④⑤**：互不牵连。Langfuse 挂了不能拖累 OpenViking。

## 4. 非阻塞采集

### 4.1 分层

```
请求协程                后台
─────────              ─────────────
span.End()
  │
  ├─ 入队（非阻塞）→ 有界队列 ──→ 批量导出 ──→ OTLP
  │   满了就丢                        │
  │                                   └─ 失败退避重试
  └─ 立即返回
```

请求协程只碰队列，**永远不碰 socket**。

### 4.2 为什么直接用手搓队列是错的

手搓"bounded channel + worker pool"看似简单，实际要自己实现：队满策略、批量聚合、失败退避、优雅关闭、导出超时隔离、丢弃计数。这些 OTel Go SDK 的 `BatchSpanProcessor` 全部内置，且默认行为正好正确：

- `MaxQueueSize` 默认 2048，满时丢弃，**不阻塞调用方**
- 独立 goroutine 批量导出，`BatchTimeout` 默认 5s
- 失败指数退避
- 丢弃数量可读

唯一必须覆盖的是导出超时：默认 10s，对隧道太长，改成 2s。

### 4.3 三处容易踩空的细节

**请求体**：`c.Request.Body` 读一次就没了，且 buffer 会被复用。必须在 relay 读取前做深拷贝。

**响应体**：流式响应要 tee，但必须设上限。默认 256 KiB，超出即停止累积、继续转发。截断要在 tee 侧做，不能事后截——否则大响应先吃满内存。

**context**：绝不能把 `c.Request.Context()` 传给导出。请求结束时它被 cancel，导出会被连带取消，等于自断。用 `context.Background()` + 独立超时。

### 4.4 埋点位置

`controller/relay.go` 的 `func Relay(c *gin.Context, relayFormat types.RelayFormat)`。

这是所有协议格式的唯一汇合点。埋在渠道适配器里要改十几个文件，且新增渠道必漏。

入口只见请求，所以要拆两段：进函数开 span 挂到 context，`defer` 里补全并结束。

## 5. 探活

### 5.1 方向：由调用方主动探

"让服务告诉 new-api 我还活着"是方向性错误——**挂掉的进程发不出心跳**。判断可用性只能由调用方做。

代价是多一个定时任务，收益是它永不说谎。

### 5.2 只探一个点

new-api 不分别探 Langfuse 和 OpenViking，只探 collector：

```
new-api ──── 每 20s，超时 300ms ────▶ collector/health
   │
   └─ 结果写 atomic.Bool，入队前 Load 一次
```

collector 内部再管下游。这样新增或替换后端不需要动网关。

### 5.3 三态 + 防抖

| 状态 | 含义 | 行为 |
|---|---|---|
| `unknown` | 启动后尚未探测 | 按可用处理，不提前丢数据 |
| `alive` | 连续 2 次成功 | 正常投递 |
| `dead` | 连续 2 次失败 | 入队前直接跳过 |

单次失败不改状态，避免隧道抖动导致来回跳。

### 5.4 探活是优化，不是地址簿

这条最容易写错。状态只用来**省掉注定失败的连接握手**，不能用来"保证成功"。

```
状态 = 便宜的本地布尔值   → 决定值不值得试
投递 = 短超时 + fail-open → 失败就丢，绝不上抛
```

一旦混成"alive 才发、发了就必须成功"，探活本身就变成了新的阻塞源。

## 6. 降级

| 故障 | 表现 | 网关行为 |
|---|---|---|
| collector 不可达 | 探活判 dead，入队跳过 | 完全正常，零额外延迟 |
| Langfuse 挂 | collector 侧写失败计数 | 正常，丢 trace |
| OpenViking 挂 | collector 侧写失败计数 | 正常，丢记忆 |
| 队列满 | 丢弃 + 计数 | 正常 |
| 上游渠道挂 | new-api 原有重试 / 禁用 | 不变 |
| 未配端点 | 采集不初始化 | 与无 Lattice 完全一致 |

collector 的 `/health` 恒返回 200，即使下游全挂。否则 Langfuse 抖一下，new-api 就停止上报，把局部故障放大成全局静默。

## 7. 到 OpenViking 的语义映射

trace 是 span 树，OpenViking 吃的是会话消息，中间要翻译：

| span 属性 | 映射 |
|---|---|
| `session.id` | `dbs-<session.id>` 作为会话 ID |
| 请求中最后一条 user 消息 | `role: user` |
| 响应完成内容 | `role: assistant` |
| span 起止时间 | `created_at`，ISO8601 带时区 |

写入后调 `commit`，`keep_recent_count: 0`。

前缀 `dbs-` 与现有豆包会话同步任务保持一致，避免同一段对话在 OpenViking 里变成两套。

## 8. 已知边界

- Langfuse 的 OTLP 端点只收 **HTTP/protobuf**，不支持 gRPC。Go SDK 默认 gRPC，必须显式覆盖，否则一直重连失败。
- Langfuse self-hosted 的 OTLP 摄入从 **v3.22.0** 起提供。
- OpenViking 的 `message_count` 在 commit 后重置为 0，真实水位要看 `total_message_count`。
- OpenViking 的 commit 返回 `accepted` 是异步抽取，立刻查 `memories_extracted` 通常还是 0，不是失败。
- 旁路组件在本地台式机，**每天 00:00 关机、次日 06:00 开机**，且可能不定时关机。离线是常态，不是异常。

## 9. 明确不做

- 不在请求路径上做记忆注入（下一阶段再议，且要单独设计降级）
- 不做实时告警
- 不改 new-api 的鉴权、计费、渠道选择
- 不引入第二套语言栈
