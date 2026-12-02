# 任务

## 1. 仓库与骨架

- [x] 建仓库、目录、文档
- [x] 关联 `git@github.com:AdrianAndroid/Lattice.git`
- [x] fork 三个上游到 `AdrianAndroid/<repo>`，建 `lattice` 分支
- [x] submodule 引入 `vendor/new-api`、`vendor/langfuse`、`vendor/openviking`

## 2. collector

> 已拆出至 `openspec/changes/002-collector-bootstrap/`，以下条目仅留作总纲索引，实际跟踪以 002 为准。

- [ ] Go module 初始化，依赖 `go.opentelemetry.io/proto/otlp`
- [ ] OTLP/HTTP 接收 `POST /v1/traces`
- [ ] `GET /health`（恒 200，含下游明细；关闭中返回 503）
- [ ] Langfuse exporter：`/api/public/otel/v1/traces`，Basic Auth，`x-langfuse-ingestion-version: 4`
- [ ] OpenViking exporter：会话消息批量写入 + commit
- [ ] 两路并发分发，失败互不影响
- [ ] 四类计数：received / forwarded / failed / dropped
- [ ] 优雅关闭：SIGTERM 后冲刷 5s

## 3. new-api 埋点

- [ ] `service/trace/` 包：初始化、no-op 分支
- [ ] `controller/relay.go` 的 `Relay()` 开 span + `defer` 收尾（带 recover）
- [ ] 请求体深拷贝，响应体 tee + 上限截断
- [ ] 探活 goroutine：20s / 300ms，三态 + 防抖，`atomic.Bool`
- [ ] 入队前读状态，dead 时跳过
- [ ] 环境变量与开关，默认关闭

## 4. 验证

- [ ] 开关关闭：响应与改动前逐字节一致
- [ ] collector 在线：Langfuse 可见完整 span
- [ ] collector 离线：1000 次压测 p99 变化 < 2%，无错误日志
- [ ] 流式 500KiB：客户端收完整，span 内 256KiB 且标记截断
- [ ] 长跑 24h：goroutine 数稳定，内存无线性增长
- [ ] 分发隔离：Langfuse 返回 500 时 OpenViking 仍收到
- [ ] OpenViking 会话名 `dbs-*`，与现有同步任务一致

## 5. 部署

- [ ] collector 容器化，加入台式机 compose
- [ ] frpc 增加 8099
- [ ] openresty 配 `trace.` 仅内网可达
- [ ] Langfuse 全套起来，锁 v3.22.0 以上
- [ ] 线上开 flag，观察 7 天
