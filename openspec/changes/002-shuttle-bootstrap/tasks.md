# 任务：shuttle 骨架

按顺序执行，每步都能独立验证。**当前全部未开始。**

## 1. 骨架

- [ ] `shuttle/go.mod`：module 路径、Go 版本与 new-api 对齐（1.26）
- [ ] `internal/config`：九个环境变量 + 缺省值 + 校验（缺 key 时判定该路禁用而非报错）
- [ ] `cmd/shuttle/main.go`：组装、启动、SIGTERM 处理

**验证**：`go build ./...` 通过，空跑启动后 `/health` 返回 200。

## 2. 接收

- [ ] `internal/ingest/decode.go`：protobuf 解码，`ptrace.Traces` 校验
- [ ] `internal/ingest/handler.go`：方法/Content-Type 判定，400/415/200 分支
- [ ] `internal/metrics`：六个计数器（received / decoded_failed / forwarded_ok / forwarded_failed / dropped / queue_depth）

**验证**：`curl --data-binary @sample.pb` 返 200；乱码 body 返 400；`GET /v1/traces` 返 405。

## 3. 队列与分发

- [ ] 有界 channel（2048）+ 2 个 worker，入队非阻塞，满即 `dropped++`
- [ ] `internal/route`：exporter 接口 + 注册表，阶段 1 只注册 Langfuse
- [ ] 关闭流程：503 → 停 listener → 冲刷 → 5s 兜底

**验证**：队列置 4、上游 hang，连发 100 次，`dropped` 应为 96 左右且响应仍全 200。

## 4. 导出

- [ ] `internal/export/langfuse.go`：原样透传字节，三个头部，2s 超时
- [ ] 失败限速日志（每 30s 一条，带累计值）
- [ ] `internal/health`：按最近 N 次导出结果推导 downstream 状态

**验证**：`httptest` 假上游，断言头部与 body 逐字节一致。

## 5. 端到端验收

- [ ] `scripts/send-span.sh`：发一个带 `gen_ai.*` 属性的最小 span
- [ ] 本地 docker 起全套 Langfuse（Postgres + ClickHouse + Redis + MinIO），跑脚本，界面能看到
- [ ] 本地 Langfuse 用 `deploy/compose/langfuse.yml` 固定版本，避免“换个版本行为就变”
- [ ] 断网 / 停 Langfuse 后重跑，`/health` 仍 200，计数正确，内存平稳

**验收门槛**：`proposal.md` 的四条全部满足。任一条不满足即不算完成。

## 6. 收尾

- [ ] `docs/deployment.md` 补 shuttle 的启动参数与端口说明
- [x] ADR-002 修订：队列容量沿用 2048，与 SDK 默认一致（口径冲突已解）
- [ ] `docs/deployment.md` 补 8098 端口与“为什么不能与 8099 合并”
- [ ] 提交后推送，不留本地

## 明确不做（本变更内）

new-api 埋点、OpenViking 语义翻译、容器镜像、frp/openresty 配置。见到这四类改动进入 002，说明范围失控。
