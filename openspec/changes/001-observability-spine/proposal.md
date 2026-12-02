# 变更 001：观测骨架

## 为什么

new-api 的 `Log` 表只记模型、token、耗时、渠道，**没有 prompt 与 completion 正文**。导致：

1. 出问题只看到"3.2s、800 token"，看不到问了什么、回了什么，无法复盘。
2. 换渠道靠配置和映射撑着，哪个渠道在什么场景更好，没有任何数据。
3. 所有对话内容随请求消失，攒不成可检索的知识。

目标：trace 存下来用于分析，并沉淀成记忆。

## 做什么

在 new-api 转发路径加**纯旁路**埋点，把每次调用的完整 trace 经 OTLP 异步送到自研 collector，再分发到 Langfuse（人看）与 OpenViking（记忆用）。

一次做到最终形态，不做"先直连 Langfuse 再补中间层"。原因见 `docs/decisions/003-self-built-collector.md`：一旦在网关里写死下游地址，加第二个后端就要回头改网关。

阶段 1（collector 骨架）已拆为独立变更 `002-collector-bootstrap`，因为它不依赖 new-api，可以单独实施与验收。本变更保留阶段 2（网关埋点）与阶段 3（记忆沉淀）。

## 不做什么

- 不在请求路径做记忆读写（留到后续变更）。
- 不改鉴权、计费、渠道选择、重试。
- 不做实时告警与监控大盘。
- 不引入第二套语言栈。

## 成功判定

1. 停掉 collector，`/v1/chat/completions` p99 变化 < 2%，成功率不变。
2. collector 离线跑 1000 次，无 goroutine 泄漏、无内存线性增长、无错误日志。
3. Langfuse 能看到一次完整调用：模型、输入、输出、耗时、token、渠道。
4. OpenViking 收到同一批消息，会话名 `dbs-<conversation_id>`，与现有同步任务一致。

第 1、2 条是硬门槛，不满足则不算完成。
