# 设计：观测骨架

原理与取舍见 `docs/architecture.md` 和 `docs/decisions/`。本文只写落地形态。

## 1. 组件边界

```
new-api ──OTLP/HTTP──▶ collector ──OTLP/HTTP──▶ Langfuse
   │                      └────HTTP────▶ OpenViking
   └──GET /health───────▶ collector
```

| 组件 | 知道什么 | 不知道什么 |
|---|---|---|
| new-api | collector 地址、一个健康状态 | 有谁在消费、下游是否健康 |
| collector | Langfuse 与 OpenViking 的地址与鉴权 | 上游是谁、有几个 |

这条边界是硬要求：新增下游时 new-api 代码零改动。

## 2. new-api 侧

### 2.1 包结构

```
service/trace/
├── init.go      # 配置读取、SDK 初始化、no-op 分支
├── capture.go   # 请求/响应正文捕获与截断
└── probe.go     # 探活 goroutine 与三态状态
```

### 2.2 配置项

| 环境变量 | 默认 | 说明 |
|---|---|---|
| `LATTICE_TRACE_ENABLED` | `false` | 总开关 |
| `OTEL_EXPORTER_OTLP_ENDPOINT` | 空 | 为空则整体 no-op |
| `OTEL_EXPORTER_OTLP_PROTOCOL` | `http/protobuf` | 必须显式设置，SDK 默认 gRPC |
| `LATTICE_PROBE_URL` | 空 | 探活地址，为空则不探活、恒按 alive |
| `LATTICE_MAX_CAPTURE_BYTES` | `262144` | 正文字节上限 |

### 2.3 span 结构

一个请求一个根 span，属性：

| 属性 | 来源 |
|---|---|
| `gen_ai.system` / `gen_ai.request.model` | 请求体 |
| `gen_ai.usage.input_tokens` / `output_tokens` | 响应或计费日志 |
| `lattice.channel.id` / `channel.name` | new-api context |
| `lattice.user.id` / `token.id` | new-api context |
| `lattice.request.body` / `response.body` | 捕获，可能已截断 |
| `lattice.capture.truncated` | 布尔 |
| `session.id` | 请求头透传，缺省不设 |

`gen_ai.*` 前缀是为了让 Langfuse 把它识别成 generation 而不是普通 observation。

### 2.4 埋点

```go
func Relay(c *gin.Context, relayFormat types.RelayFormat) {
    span := trace.Start(c)        // 关掉时返回 nil，后续全为空操作
    defer span.End(c)             // 内部 recover，绝不上抛
    // ... 原有逻辑不变
}
```

两条纪律：

- `Start` 在开关关闭时不创建任何对象，返回 nil 哨兵，避免 nil 判断散落。
- `End` 内部套 `recover()`。埋点代码 panic 必须被吞掉，不能让它影响网关。

## 3. collector 侧

### 3.1 接口

| 方法 | 路径 | 说明 |
|---|---|---|
| POST | `/v1/traces` | OTLP/HTTP，protobuf 与 JSON 都收 |
| GET | `/health` | 恒 200，body 带下游状态 |

### 3.2 分发

接收后按 span 属性分流，两路并发执行，各自独立超时与重试：

- **Langfuse 路**：整批转发，不做逐条筛选。失败按 3 次退避重试，仍失败则丢弃并计数。
- **OpenViking 路**：只有带 `session.id` 的 trace 才走。按 session 分组，提取 user/assistant 消息，批量写入，最后 commit。

两路不共享结果。Langfuse 成功不因 OpenViking 失败回滚，反之亦然。

### 3.3 到 OpenViking 的转换

```
span(lattice.request.body)  ──▶ messages[role=user]
span(lattice.response.body) ──▶ messages[role=assistant]
span.start_time             ──▶ created_at
```

只取每个 trace 的根 span，子 span（工具调用、重试）不产生消息，否则会让会话里塞满噪声。

同一 session 的多条消息合并成一批，避免逐条 commit。

### 3.4 优雅关闭

收到 SIGTERM 后：

1. `/health` 立即返回 503，让上游停止投递。
2. 冲刷内存中待发的批次，最多等 5s。
3. 超时则丢弃并记录丢弃数。

## 4. 错误处理

| 场景 | 处理 |
|---|---|
| 配置缺失 | 启动即 no-op，打一条 info 日志 |
| 探活失败 | 改状态，不打日志（关机是常态，打日志会刷屏） |
| 导出失败 | SDK 内部重试，最终丢弃计数 |
| 上游请求体过大 | 只捕获前 N 字节，标记截断 |
| OpenViking commit 报错 | 记错误日志与计数，不影响 Langfuse 路 |
| collector 重启 | 无状态，重启后从新数据开始；缺口不补 |

## 5. 测试

| 用例 | 方式 |
|---|---|
| 开关关闭时零开销 | 基准测试对比 `Relay` 前后 ns/op |
| 队列满不阻塞 | 构造满队列，断言 `End` 返回时间 < 1ms |
| 导出超时不影响请求 | 起一个黑洞监听，断言请求正常返回 |
| 探活防抖 | 注入失败/成功序列，断言状态翻转次数 |
| 正文截断 | 1MiB 响应，断言 span 内 256KiB 且客户端收到完整 |
| 分发隔离 | Langfuse mock 返回 500，断言 OpenViking 仍收到 |

不追求覆盖率，只保这几条真实契约。
