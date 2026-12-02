# 任务：shuttle 骨架（含容器与只读面板）

按顺序执行，每步都能独立验证。状态截至 2026-12-02 夜。

## 1. 骨架

- [x] `shuttle/go.mod`：module `github.com/adrianandroid/lattice/shuttle`，与 new-api 对齐 go 1.26
- [x] `internal/config`：环境变量集中收口 + 校验（端口不得相同、队列/worker/超时必须为正）
- [x] `cmd/shuttle/main.go`：组装、启动、SIGTERM 处理、`healthcheck` 子命令（distroless/无 curl 环境靠它做容器健康检查）
- [x] `internal/version`：构建期 `-ldflags -X` 注入版本与 commit

**验证**：`go build ./...` 通过（已在 Mac mini、台式机各跑一次）。

## 2. 接收

- [x] `internal/ingest/handler.go`：方法 405 / Content-Type 415 / 超大 body 400 / 解码失败 400 / 成功 200
- [x] 解码只做校验，入队的是原始字节（下游要的必须是上游原样，不能中途重新序列化）
- [x] `internal/metrics`：六个计数器，`Snapshot()` + 手写 Prometheus 文本（不引 client_golang）

**验证**：`internal/ingest/handler_test.go` 六条用例全绿，含“队列满仍返 200”。

## 3. 队列与分发

- [x] 有界 channel（默认 2048）+ 2 worker，`select/default` 非阻塞入队，满即 `dropped++`
- [x] `internal/route`：`Exporter` 接口 + 注册表，本期只注册 Langfuse
- [x] 关闭流程：503 → 停 listener → 冲刷 → `SHUTDOWN_GRACE` 兜底
- [x] 关闭时不 close queue（否则并发入队会 send on closed channel），用 closing 标志 + 轮询排空

**验证**：`router_test.go` 覆盖非阻塞、排空不丢、失败计数与健康联动、关闭后投递被丢弃。

## 4. 导出

- [x] `internal/export/langfuse.go`：原样透传字节、透传 Content-Type、`x-langfuse-ingestion-version: 4`、Basic Auth
- [x] 2s 独立超时，非 2xx 记失败，读完 body 保连接复用
- [x] 失败日志 30s 限速并带累计
- [x] `internal/health`：连续 2 次同向结果才切状态（unknown / alive / dead）

**验证**：`langfuse_test.go` 断言三个头部、body 逐字节一致、5xx 报错、超时生效。

## 5. 只读面板

- [x] 双 listener：`:8099` 采集、`:8098` 面板，两端口必须分开（用同一端口会把无鉴权写入口拖给反代）
- [x] `GET /api/snapshot`：300 点 × 1s 队列曲线 + 六计数器 + 下游三态
- [x] `GET /api/logs`、`GET /api/logs/stream`（SSE，订阅者慢就丢帧，绝不阻塞写日志）
- [x] `GET /metrics` Prometheus 文本、`GET /health` 双端口都通
- [x] `LATTICE_UI_TOKEN` 非空时面板要求 Bearer，`/health` 豁免
- [x] 面板前端 `internal/dashboard/web/index.html`（embed，无外部 CDN 依赖）

**验证**：浏览器打开 `http://192.168.2.2:8098`，曲线随流量变化，日志实时滚动。

## 6. 容器化

- [x] `Dockerfile` 双 target：`dev`（golang 镜像 + `go run`）、`prod`（静态二进制 + alpine + 非 root 10001）
- [x] `HEALTHCHECK` 用自身 `healthcheck` 子命令，不依赖 curl
- [x] `deploy/compose/docker-compose.yml`：只读根文件系统、日志轮转、健康检查
- [x] `deploy/shuttle.env.example`：所有可调项 + 注释
- [x] 构建不依赖代理：`GOPROXY=goproxy.cn`，基础镜像走本机 docker 镜像源

**验证**：台式机 `docker compose up -d --build` 成功，容器 Up (healthy)。

## 7. 端到端验收

- [x] `cmd/sendspan` + `scripts/send-span.sh`：发带 `session.id` / `gen_ai.*` 的最小 span
- [x] shuttle 容器内收到 span，`received` 计数增长，队列不积压
- [x] 台式机起 Langfuse v3（复用 tsdd-minio 的 `langfuse` bucket），面板上 `forwarded_ok` 增长
- [x] Langfuse 界面能看到 `chat` 生成记录，`session.id` 聚成一条会话
- [x] 停掉 Langfuse：`/health` 仍 200、`forwarded_failed` 增长、下游转 dead、内存不涨
- [ ] `tc qdisc netem` 加 30ms/1% 丢包，验证 2s 超时与重试不发生雪崩

**验收门槛**：`proposal.md` 四条全部满足。任一条不满足即不算完成。

## 8. 收尾

- [ ] `docs/deployment.md` 补 shuttle 端口、环境变量、面板地址
- [x] ADR-002 修订：队列容量沿用 2048，与 SDK 默认一致
- [ ] 提交后推送，不留本地

## 明确不做（本变更内）

new-api 埋点、OpenViking 语义翻译、frp/openresty 对外暴露、面板写操作（启停/改配置/清计数）。
见到这几类改动进入 002，说明范围失控。
