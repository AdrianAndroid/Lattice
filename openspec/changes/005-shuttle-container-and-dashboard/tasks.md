# 任务：shuttle 容器化 + 只读监控面板

前置：002 已产出可编译的二进制。**当前全部未开始。**

## 1. 镜像

- [ ] `shuttle/Dockerfile`：多阶段，`CGO_ENABLED=0`，`-trimpath -ldflags="-s -w -X ...version"`
- [ ] 运行层用 distroless/static:nonroot，确认镜像 < 20MB
- [ ] `cmd/shuttle`: 增加 `healthcheck` 子命令（GET /health，200 退 0，否则退 1）
- [ ] 版本注入：commit、构建时间，暴露在 `/health` 与面板

**验证**：`docker images` 看体积；`docker run --rm shuttle:dev healthcheck; echo $?` 为 0。

## 2. 端口（002 已拆好，本变更只做验证）

- [x] 两条 listener 已在 002 拆开：`:8099` 只挂 `/v1/traces` 与 `/health`，`:8098` 挂 `/health`、`/metrics`、`/api/snapshot`
- [ ] 回归验证：`:8099` 上访问 `/` 返 404；`:8098` 上 POST `/v1/traces` 返 404
- [ ] 容器端口映射写成 `127.0.0.1:8099:8099` 与 `192.168.2.2:8098:8098`

**验证**：从局域网另一台机器连宿主 `8099` 超时、连 `8098` 成功。

## 3. 面板

- [ ] `internal/dashboard`：环形缓冲（300 × 8 int64）+ 1s 采样 goroutine
- [ ] `GET /api/snapshot`：返回采样数组与当前状态
- [ ] `web/index.html` + `embed.FS`：四张卡、队列曲线、下游状态、版本栏
- [ ] 无外部资源：断网打开无 404、无阻塞加载

**验证**：`docker run` 后浏览器打开 `http://192.168.2.2:8098`，数据每秒刷新；压测时曲线同步上涨。

## 4. 鉴权

- [ ] `LATTICE_UI_TOKEN` 非空时，UI 路径校验 `Authorization: Bearer`，`/health` 豁免
- [ ] token 错误返回 401，不泄露任何内部状态

**验证**：无 token 访问 `/api/snapshot` 返 401；带 token 返 200。

## 5. 部署

- [ ] `deploy/compose/shuttle.yml`：`ports` 写成 `127.0.0.1:8099:8099` 与 `192.168.2.2:8098:8098`
- [ ] `read_only`、`cap_drop: ALL`、`user: 65532:65532`、`mem_limit: 128m`、`tmpfs /tmp`
- [ ] `shuttle.env.example` 入库，`.env` 进 `.gitignore`
- [ ] `docs/deployment.md` 补 8098 端口与"为什么不能合并端口"一段

**验证**：`docker inspect` 确认非 root、只读；从局域网另一台机器连 `8099` 超时、连 `8098` 成功。

## 6. 回归

- [ ] 面板开启下重跑 002 的压测：p99 变化 < 2%，goroutine 数稳定
- [ ] SIGTERM：容器 5s 内退出，退出码 0，在途批次冲刷完成
