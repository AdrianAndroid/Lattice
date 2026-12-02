# 变更 007：new-api 埋点（latticetrace）

> 状态：**实施中**。目标是用**真实模型、真实聊天请求**打通 `new-api → shuttle → Langfuse`。

## 为什么

shuttle 已经把「收 OTLP、入队、转 Langfuse」跑通了，但送进去的 span 是 `sendspan` 造的假数据。整条链路要算真正可用，必须由网关自己在真实转发结束后吐出 span。这一步不做，Lattice 的第一条承诺（每次 LLM 调用都留痕）就是空的。

## 做什么

在 new-api 仓库新增 `pkg/latticetrace`，并在 `controller/relay.go` 的 `Relay()` 里挂一个 defer：

1. **只读不阻塞**。`RecordRelay` 只做内存读取 + 序列化 + 非阻塞入队，队列满直接丢弃并计数，绝不给请求路径加等待时间。
2. **可关断**。`LATTICE_TRACE_ENDPOINT` 为空时整个包 no-op，不建队列、不起 goroutine；网关行为与未部署时完全一致。
3. **OTLP/JSON**。用 `http/json` 编码走 `POST /v1/traces`，不引入 protobuf 依赖，shuttle 侧用 protojson 已可解。
4. **不含正文**。只发元数据属性，不发 prompt、不发模型回答。

## 不做什么

- 不改计费、不改重试、不改响应体、不改任何既有 header。
- 不做采样开关（本期全量，靠 shuttle 的有界队列兜底）。
- 不接 OpenViking。

## 成功判定

台式机上的 new-api（源码构建）用真实云端网关作上游，通过 **new-api 自带聊天界面**发一条真实消息，Langfuse 里出现对应 trace，且 shuttle 面板 `received/forwarded_ok` 同步增长；关掉 shuttle 后网关请求仍然正常返回。
