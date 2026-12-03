# 018 · new-api 正文镜像

## 为什么

007 的设计约束里写着「不含正文」——span 只发元数据。用户现在要求：**经过 new-api 的数据
全部转发给 shuttle，一个给上游、一个给采集端**，同时**不能影响网关性能**。

## 做什么

- `LatticeTrace.CaptureBody`（默认开）+ `LatticeTrace.BodyMaxKB`（默认 16，1–64）：
  - 请求体：收尾时用 `BodyStorage.NewReader()` 拿独立游标，只读 `BodyMaxKB` 那么多字节，
    读完即弃，不动原游标。
  - 响应体：`latticetrace.CaptureWriter` 包一层 `gin.ResponseWriter`，
    `Write`/`WriteString` 原样写回客户端，同时 memcpy 一份到定长缓冲。
- 两份正文按 `lattice.request_body` / `lattice.response_body` 随 span 一起发（异步队列，队列满即丢）。
- 向量模型（名字含 `embed`）跳过镜像：响应是一坨浮点数，纯浪费带宽。
- 实时语音（`RelayFormatOpenAIRealtime`）不套 writer：那条路径会 hijack 连接。

## 性能边界

- 每条请求额外开销：一次 `memcpy`（≤16KB × 2）+ 一次副本读取；
  不加锁、不解析 JSON、不做 IO。
- 发送仍然在后台 goroutine；客户端与上游拿到的字节完全不变。
- 单条 span 体积上限约 32KB，队列 2048 条 → 极端情况约 64MB 内存，正常流量远低于此。

## 不做

- 不做全量无限镜像：16KB 之后截断并标注 `...(truncated NB)`。
- 不在 new-api 里解析正文（摘要由 shuttle 做，网关只负责搬字节）。
