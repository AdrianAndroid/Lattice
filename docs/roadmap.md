# 路线

每个阶段都必须独立可用、可验收，不允许"全部做完才能看到东西"。

## 阶段 0：骨架（已完成）

- [x] 仓库、目录、文档、openspec 上下文
- [x] 变更 001 的提案、设计、规格

## 阶段 1：collector 起得来、收得住

- [ ] Go 服务，`GET /health` 恒 200
- [ ] `POST /v1/traces` 接收 OTLP/HTTP
- [ ] 转发到 Langfuse，带 Basic Auth 与 `x-langfuse-ingestion-version: 4`
- [ ] 接收/成功/失败/丢弃四类计数

**验收**：用 `curl` 手工发一个 span，Langfuse 界面能看到它。

**这一阶段不需要 new-api 参与**，可以先在笔记本上跑。

## 阶段 2：new-api 埋点

- [ ] `service/trace/` 包，未配端点则 no-op
- [ ] `Relay()` 开 span + defer 收尾
- [ ] 请求体深拷贝、响应体 tee + 256KiB 截断
- [ ] 探活 goroutine，三态 + 防抖
- [ ] feature flag 默认关闭

**验收**：

1. flag 关闭，响应与改动前逐字节一致。
2. flag 打开、collector 在线，Langfuse 能看到真实调用。
3. flag 打开、collector 离线，压测 1000 次，p99 变化 < 2%，无错误日志，goroutine 数稳定。

第 3 条是这个阶段的核心，前两条只是功能验证。

## 阶段 3：记忆沉淀

- [ ] OpenViking exporter：会话消息批量写入
- [ ] commit 触发抽取
- [ ] `session.id` → `dbs-<id>` 映射
- [ ] 与现有豆包同步任务的会话前缀对齐

**验收**：一次 new-api 调用后，OpenViking 对应会话的 `total_message_count` 增加，commit 返回 `accepted`。

注意抽取是异步的，`memories_extracted` 立刻为 0 是正常的。

## 阶段 4：上机

- [ ] collector 容器化，加入台式机 compose
- [ ] frpc 增加 8099 映射
- [ ] openresty 配置 `trace.` 仅内网可达
- [ ] Langfuse 全套起来（Postgres + ClickHouse + Redis + MinIO）
- [ ] 线上打开 flag，观察一周

**验收**：连续 7 天，网关侧零错误、零延迟回归；Langfuse 有完整数据；关机时段自动降级无告警。

## 阶段 5：往后

这些都不属于变更 001，列在这里只是确保架构容得下：

- **记忆注入**：请求前从 OpenViking 检索相关记忆，注入 system prompt。这是唯一会进入请求路径的旁路能力，必须单独设计降级——记忆服务挂了要静默跳过，不能让请求失败。
- **prompt 管理**：版本化 prompt，与 trace 关联，能回答"换了 prompt 之后效果变了吗"。
- **eval**：对历史 trace 批量重跑，比较不同模型/渠道的输出质量。
- **成本归因**：把 trace 与 new-api 的计费记录对齐，回答"钱花在哪"。

它们每一个都是格构上的一个新节点，接入方式一致：新增 exporter 或新增服务，不改网关主干。
