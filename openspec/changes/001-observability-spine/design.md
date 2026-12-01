# 设计：观测骨架

## 1. 关键决策

### 1.1 用 OTel SDK 的 BatchSpanProcessor，不自研队列

自研一个"有界 channel + worker pool"看起来简单，实际要自己处理：队满丢弃策略、批量聚合、失败退避、优雅关闭、超时隔离。这些 OTel Go SDK 的 `BatchSpanProcessor` 全都自带，且行为正是需要的：

| 需求 | SDK 默认行为 | 是否需要调 |
|---|---|---|
| 有界队列 | `WithMaxQueueSize`，默认 2048 | 调到 1024，更早暴露问题 |
| 满则丢弃 | 队列满时丢弃并计入 `dropped` 计数，**不阻塞调用方** | 否 |
| 后台批量导出 | 独立 goroutine，`BatchTimeout` 默认 5s | 保持 |
| 失败退避重试 | 指数退避，最长 30s | 保持 |
| 调用方零等待 | `OnEnd` 只做非阻塞入队 | 否 |

唯一必须显式覆盖的是**导出超时**：OTLP exporter 默认 10s，对 frp 隧道太长。设 2s。

### 1.2 埋点在 `Relay` 入口，不在渠道适配器

位置：`vendor/new-api/controller/relay.go` 的 `func Relay(c *gin.Context, relayFormat types.RelayFormat)`。

理由：这是所有协议格式（OpenAI / Claude / Gemini / 流式 / 非流式）的唯一汇合点。埋在适配器里需要改十几个文件，且未来新增渠道会漏。

入口只能拿到请求，拿不到响应。所以拆成两段：

```
Relay() 开始  → 开 span，挂到 context
Relay() 结束  → 读 context 里的已捕获内容，补全 span，End()
```

用 `defer` 保证异常路径也收尾。

### 1.3 正文捕获：TeeReader + 上限截断

请求体：`c.Request.Body` 被 relay 读取后会消耗，且 buffer 会被复用（`c.GetRawData` 后 `PutBack`）。在 span 里存 `c.GetRawData()` 的**深拷贝**，或读前 Tee 一份。

响应体：
- 非流式：在写回客户端前拿完整 body。
- 流式：tee 到一个 `bytes.Buffer`，设 `max_capture_bytes = 256 << 10`，超出即停止累积但继续转发。

截断必须在 tee 侧做，不能事后截——否则大响应会先把内存吃掉。

### 1.4 探测：主动探活 + 三态模型

new-api 只探**一个**地址：collector 的 `/health`。

```
                    每 20s，超时 300ms
new-api ──────────────────────────────▶ collector/health
   │ 结果写入 atomic.Bool（不写文件、不加锁）
   │
   └─ 入队前 Load() 一次：dead 就跳过，省掉注定失败的连接握手
```

- 三态：`unknown` / `alive` / `dead`。启动为 `unknown`，按 `alive` 处理（首次别急着判死）。
- 判死：连续 2 次失败。判活：连续 2 次成功。防抖，避免 frp 抖动导致的来回跳。
- **这是优化，不是地址簿**。即使 `alive`，投递仍可能失败；投递侧必须独立 fail-open。
- 探活 goroutine 独立于请求，`context.Background()` + 独立超时，与任何请求生命周期无关。

不采用"服务上报心跳"：挂掉的进程发不出心跳，这是方向性错误。

## 2. collector

### 2.1 为什么不直接用 OTel Collector

官方 collector 能做"OTLP 进、OTLP 出"，Langfuse 也确实是 OTLP 后端，理论上 `new-api → collector → langfuse` 可以零代码。

但 OpenViking **不是 OTLP 后端**，它吃的是 `POST /api/v1/sessions/{id}/messages/batch`，body 是 `{role, content, created_at}`。从 span 到这个消息结构之间需要真实的语义转换：判断哪些 span 是用户消息、哪些是助手回复、如何映射到会话 ID、如何跳过工具调用噪声。

这层转换没有现成组件，必须自研。既然必须自研，"转发 Langfuse"这件事顺手一起做，比跑两个进程（官方 collector + 自研翻译器）更干净。

### 2.2 结构

```
collector/
├── main.go            # 启动、配置、优雅关闭
├── receiver/          # OTLP/HTTP 接收 (POST /v1/traces)
├── router/            # 分发决策：按 trace 属性选路
├── exporter/
│   ├── langfuse.go    # OTLP/HTTP → /api/public/otel/v1/traces
│   └── openviking.go  # 会话消息批量写入 + commit
└── health/            # GET /health，聚合下游状态
```

### 2.3 到 OpenViking 的语义映射

| trace 属性 | 映射 |
|---|---|
| `session.id` | 拼成 `dbs-<session_id>` 作为 OpenViking session |
| 请求消息（role=user，最后一条） | 推 `role: user` |
| 响应完成内容 | 推 `role: assistant` |
| span 的 `start_time` / `end_time` | `created_at`，ISO8601 带时区 |

推送后调 `POST /api/v1/sessions/{id}/commit`，`keep_recent_count: 0`。

与现有「豆包会话同步」定时任务的 session 命名保持同一前缀 `dbs-`，避免 OpenViking 侧出现两套同义会话。

### 2.4 collector 的健康语义

`GET /health` 返回 200 表示"**能收**"，不代表"下游全通"。

下游不通时：仍在本地缓冲，写入失败则丢弃并计数，**不返回非 200**。否则 new-api 会因为 Langfuse 挂了而停止上报，把一次局部故障放大成全局静默。

## 3. 降级矩阵

| 故障 | 表现 | 网关行为 |
|---|---|---|
| collector 不可达 | 探活判死，入队被跳过 | 完全正常，零额外延迟 |
| Langfuse 挂 | collector 侧写失败，计数 | 正常，丢 trace |
| OpenViking 挂 | collector 侧写失败，计数 | 正常，丢记忆 |
| 队列满 | 丢弃 + `dropped` 计数 | 正常 |
| 上游渠道挂 | new-api 原有重试 / 禁用逻辑 | 不变 |
| 未配 `OTEL_EXPORTER_OTLP_ENDPOINT` | 整个采集不初始化 | 与无 Lattice 完全一致 |

## 4. 风险

| 风险 | 处理 |
|---|---|
| trace 含明文 prompt，泄露面大 | 仅内网可达，不公网暴露；`trace.` 域名只走隧道 |
| 大响应撑爆内存 | `max_capture_bytes` 硬上限，tee 侧截断 |
| 高频请求打满队列 | 有界队列 + 丢弃计数，宁可丢不可堵 |
| 台式机不定时关机 | 预期行为，不告警；恢复后自动半开 |
| 改 new-api 影响线上 | 所有改动走 feature flag，默认关闭，先在本地实例验证 |

## 5. 实施顺序

1. collector 骨架 + `/health` + Langfuse 转发（可独立验证）
2. new-api 埋点（flag 关闭）+ 本地验证延迟无回归
3. OpenViking 映射 + 联调
4. 部署到台式机，打通 frp 链路
5. 打开 flag，观察一周
