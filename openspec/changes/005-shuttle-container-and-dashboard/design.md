# 设计：shuttle 容器化 + 只读监控面板

原理见 `docs/architecture.md` 与 `002` 的 `design.md`。本文只写容器与面板的落地形态。

## 1. 镜像

```
golang:1.27-alpine          ← CGO_ENABLED=0 go build -trimpath -ldflags="-s -w"
        ↓
gcr.io/distroless/static:nonroot   ← 无 shell、无包管理器、UID 65532
```

- 静态链接，`CGO_ENABLED=0`，跑在 scratch 级的运行层里。
- 不装 `curl`/`wget` 做健康检查——distroless 里没有 shell。改用 `shuttle healthcheck` 子命令（自己发一个 `GET /health`，200 则退出 0），compose 的 `healthcheck.test` 直接调它。
- 时间用 UTC，日志到 stdout，由 docker 收集，不写文件。
- 二进制版本信息通过 `-ldflags -X` 注入 commit 与构建时间，面板上显示。

## 2. 运行约束

| 项 | 值 | 理由 |
|---|---|---|
| `user` | `65532:65532`（nonroot） | 不需要任何特权 |
| `read_only` | `true` | 服务不写盘，只读根文件系统是最强的不写盘证明 |
| `security_opt` | `no-new-privileges` | |
| `cap_drop` | `ALL` | 只要监听高位端口 |
| `mem_limit` | `128m` | 队列 1024 × 典型 body，留足余量 |
| `restart` | `unless-stopped` | |
| `tmpfs` | `/tmp:size=8m` | 少数库的临时目录需求 |

配置全部来自 `env_file`，compose 里不出现明文密钥——`.env` 进 `.gitignore`，仓库只留 `shuttle.env.example`。

## 3. 端口与威胁模型（本变更最容易做错的地方）

两个端点的性质完全不同：

| 端口 | 用途 | 鉴权 | 暴露面 |
|---|---|---|---|
| `:8099` | OTLP 接收 `/v1/traces` | **无**（new-api 直连） | 仅回环/隧道内 |
| `:8098` | UI + `/metrics` + `/api/snapshot` | 可选 Bearer token | 内网，或经 openresty + basic auth |

**必须分开的理由**：`/v1/traces` 天生无鉴权，一旦和 UI 共端口，为了让人访问 UI 而做的任何反代、任何 `0.0.0.0` 绑定，都会顺带把一个无鉴权写入口拖到公网。`deployment.md` §8.1 已经明令禁止这条路，本变更不能自己开个后门。

容器化带来的坑：**容器里的 `127.0.0.1` 不是宿主的 `127.0.0.1`**。所以：

```yaml
ports:
  - "127.0.0.1:8099:8099"     # 宿主回环，保持原有保证
  - "192.168.2.2:8098:8098"   # 仅内网网卡
```

如果写成 `"8099:8099"`，等于 bind 到 `0.0.0.0`，局域网可写、隧道可穿——一个改名的漏洞。

## 4. 面板

单页，`embed.FS` 打包，三块内容：

- **顶栏**：版本、commit、运行时长、健康灯（`ok` / `shutting-down`）
- **四张卡**：received、dropped、forwarded_ok / failed、queue_depth（含 5 分钟曲线）
- **下游**：`langfuse` 的 `unknown/alive/dead`，附最近一次成功/失败的时间

数据源三层，各司其职：

| 端点 | 数据 | 谁用 |
|---|---|---|
| `/health` | 当前状态 + 六计数器 | new-api 探活、面板首屏 |
| `/metrics` | 文本格式，Prometheus 可抓 | 长期趋势 |
| `/api/snapshot` | 最近 300 个采样点 | 面板画曲线 |

采样在后台做：一个 goroutine 每 1s 读一次 `atomic` 变量写进环形缓冲，**与请求路径零交互**，所以不会影响 p99。环形缓冲固定 300 × 8 个 int64 ≈ 19KB，不需要锁外的东西。

前端只写原生 JS + Canvas/SVG，不引任何 CDN 资源——断网、内网、气隙环境都要能打开。

## 5. 可选鉴权

`LATTICE_UI_TOKEN` 为空时 UI 无鉴权（默认，符合"内网可信"现状）；非空时，除 `/health` 外所有 UI 路径要求 `Authorization: Bearer <token>`。`/health` 永远免鉴权，因为探活不该被 token 挡住。

不做 session、不做登录页、不做多用户。

## 6. 明确不做

- 不做 trace 内容浏览（那是 Langfuse 的活儿，shuttle 不存正文）
- 不做日志页面（日志在 stdout）
- 不做告警推送
- 不做多实例聚合（单实例、单面板）
