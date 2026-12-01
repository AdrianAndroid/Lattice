# ADR-003：自研 collector，而不是直连 Langfuse

- 状态：已采纳
- 日期：2026-12-01

## 背景

Langfuse 本身是 OTLP 后端，new-api 配三个环境变量就能直连，中间不需要任何组件。第一版直连、以后再补中间层，是常见的演进路径。

## 决策

一次性做到最终形态：new-api 只认 collector，Langfuse 与 OpenViking 都在 collector 之后。

## 理由

直连的代价不在当下，在未来。

第一，OpenViking 不是 OTLP 后端。它吃的是 `POST /api/v1/sessions/{id}/messages/batch`，body 为 `{role, content, created_at}`。从 span 到这个消息结构之间需要真实语义判断：哪些 span 是用户消息、哪些是助手回复、如何取会话 ID、如何跳过工具调用噪声。这层没有现成组件。

第二，一旦在 new-api 里写死 Langfuse 的地址、鉴权头和协议版本，以后加第二个后端就必须回头改网关源码并重新发布。这直接违反 ADR-001 立下的边界：**网关只负责转发，不负责知道下游是谁。**

而 fork 过的仓库改起来成本不低——升级上游要 rebase，每多一处与上游无关的本地改动，冲突面就大一分。把这类改动压在网关里，等于持续为它付利息。

自研 collector 的额外成本是一个 Go 服务和一份部署配置；收益是网关侧只需要一个 endpoint、一个布尔值、一个探活 goroutine。

## 代价

- 多一个需要维护的进程。
- collector 成为单点——但它本来就是单点，是旁路数据唯一的出口。
- 下游故障要在 collector 内部处理，不能指望网关兜底。

## 备注

官方 OTel Collector 在这个位置上不划算：它能做"OTLP 进、OTLP 出"，但 OpenViking 的翻译它做不了。跑"官方 collector + 自研翻译器"两个进程，比一个自研服务更重。
