# 变更 001：观测骨架（Observability Spine）

## 为什么

现在 new-api 的 `Log` 表只记了模型、token 数、耗时、渠道，**没有 prompt 和 completion 正文**。这导致三个问题：

1. 出了问题只能看到"耗时 3.2s、token 800"，看不到当时到底问了什么、回了什么，无法复盘。
2. 换渠道是靠改配置和映射撑着的，哪个渠道在什么场景下更好，没有任何数据支撑。
3. 所有对话内容随请求结束就消失，攒不成可检索的知识。

用户的目标是把 trace 存下来做分析，并且沉淀成类似知识库的东西。

## 做什么

在 new-api 的转发路径上加一个**纯旁路**埋点，把每次调用的完整 trace 通过 OTLP 异步发到自研 collector，collector 再分发到 Langfuse（人看）和 OpenViking（记忆用）。

一次性做到最终形态，不做"先直连 Langfuse、以后再补 collector"的两段式——因为一旦 new-api 里写死了 Langfuse 的地址与协议，后续加 OpenViking 时必须回头改网关，这恰好违反"采集不得侵入网关"的底线。

## 不做什么

- 不在请求路径上做任何记忆读写（OpenViking 的注入留到后续变更）。
- 不改 new-api 的鉴权、计费、渠道选择、重试逻辑。
- 不做实时告警与监控大盘。
- 不引入第二套运行时（collector 用 Go，与 new-api 同栈）。

## 成功判定

1. 停掉 collector，`new-api` 的 `/v1/chat/completions` p99 延迟变化在噪声范围内（< 2%），成功率不变。
2. 拔掉 collector 后连续跑 1000 次请求，new-api 进程无 goroutine 泄漏、无内存线性增长、无错误日志。
3. 正常运行下，Langfuse 里能看到一次完整调用：模型、输入、输出、耗时、token、渠道。
4. OpenViking 侧能收到同一批消息，session 命名规则为 `dbs-<conversation_id>`（与现有豆包同步任务保持一致）。
