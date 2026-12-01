# 任务

## 1. 骨架

- [x] 建仓库与目录结构
- [x] 写 openspec 项目上下文与本变更
- [ ] fork 三个仓库到 `AdrianAndroid/<repo>`，建 `custom` 分支
- [ ] 以 submodule 引入 `vendor/new-api`、`vendor/langfuse`、`vendor/openviking`

## 2. collector

- [ ] Go module 初始化，依赖 `go.opentelemetry.io/proto/otlp`
- [ ] OTLP/HTTP 接收 `POST /v1/traces`
- [ ] `GET /health`（恒 200，含下游状态明细）
- [ ] Langfuse exporter：`otlphttp`，`/api/public/otel/v1/traces`，Basic Auth 头，`x-langfuse-ingestion-version: 4`
- [ ] OpenViking exporter：会话消息批量写入 + commit
- [ ] 写失败计数、丢弃计数、指标端点
- [ ] 优雅关闭：收到 SIGTERM 后冲刷队列，最多等 5s

## 3. new-api 埋点

- [ ] 新增 `service/trace/` 包：初始化 SDK，未配端点则 no-op
- [ ] `controller/relay.go` 的 `Relay()` 开 span + `defer` 收尾
- [ ] 请求体深拷贝捕获，响应体 tee + 256KB 截断
- [ ] 探活 goroutine：20s / 300ms，三态 + 防抖，`atomic.Bool` 发布
- [ ] 入队前读状态，dead 时直接跳过
- [ ] feature flag `TRACE_ENABLED`，默认 false

## 4. 验证

- [ ] flag 关闭时，`/v1/chat/completions` 行为与改动前一致（diff 响应头与日志）
- [ ] flag 打开、collector 在线：Langfuse 可见完整 span
- [ ] flag 打开、collector 离线：压测 1000 次，p99 变化 < 2%，无错误日志
- [ ] 流式响应：500KB 返回体被截断到 256KB，客户端收到的内容完整
- [ ] 长跑 24h：goroutine 数稳定，内存无线性增长
- [ ] OpenViking 侧收到消息，session 命名 `dbs-*` 与现有同步任务一致

## 5. 部署

- [ ] collector 容器化，加进台式机 compose
- [ ] frpc 增加 collector 端口映射
- [ ] openresty 加 `trace.zhaojian.xin`，仅内网可达
- [ ] `langfuse.zhaojian.xin` 打通自托管 Langfuse（Postgres + ClickHouse + Redis + MinIO）
- [ ] 线上切换 flag，观察一周
