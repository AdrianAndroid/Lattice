# 部署

## 1. 拓扑

```
公网
 │
 ▼
┌───────────────────────────────────────────┐
│ 阿里云 ECS  8.152.204.58                   │
│  ┌─────────────┐   ┌────────┐              │
│  │ openresty   │   │ frps   │              │
│  │ :80/:443    │   │ :7000  │              │
│  └──────┬──────┘   └───┬────┘              │
└─────────┼──────────────┼───────────────────┘
          │              │ frp 隧道
          │              ▼
          │   ┌──────────────────────────────┐
          │   │ 本地台式机 192.168.2.2         │
          │   │  frpc                         │
          │   │  ├─ shuttle        :8099     │
          │   │  ├─ langfuse       :3000      │
          │   │  └─ openviking    :8090      │
          │   └──────────────────────────────┘
          │
       反代到 new-api（真实上游位置待确认）
```

两段链路：**frpc 打洞 → ECS 上的 frps → openresty 按域名分发**。域名是唯一稳定的入口，端口和机器都可以换。

## 2. 域名

| 域名 | 指向 | 暴露 |
|---|---|---|
| `newapi.zhaojian.xin` | new-api | 公网 |
| `openviking.zhaojian.xin` | 台式机 :8090 | 公网 |
| `langfuse.zhaojian.xin` | 台式机 :3000 | 公网 |
| `trace.zhaojian.xin` | 台式机 :8099 | **仅隧道内，不公网暴露** |

`trace.` 不开公网，因为 shuttle 的 `/v1/traces` 接收的是**明文 prompt**。它只需要被 new-api 访问，而 new-api 通过 `192.168.2.2:8099` 或隧道内地址直连即可。

## 3. 可用性

台式机每天 **00:00 关机、次日 06:00 开机**，且可能不定时关机。

这意味着：

- 上述三个域名每天有 6 小时不可用，这是**设计内的**，不是故障。
- new-api 的探活会在这段时间判定 shuttle 为 `dead`，停止投递，06:00 后自动恢复。
- OpenViking 的定时同步任务会在这段时间探测失败并跳过，属于预期。

因此：**任何监控告警都不能以这三个域名的可用性为依据**，否则每晚都会响一次。

## 4. 版本要求

| 组件 | 要求 | 原因 |
|---|---|---|
| Langfuse | ≥ v3.22.0 | OTLP 摄入端点从此版本提供，低于此只能走已废弃的 ingestion API |
| ClickHouse | 随 Langfuse compose 锁定 | 版本不匹配会导致迁移失败 |
| new-api | ≥ v1.0.0-rc.52 | 当前线上版本，埋点基于此代码结构 |
| Go（shuttle） | 与 new-api 一致 | 复用工具链，不引入第二套 |

**不要用 `latest` 标签。** 这是自建服务，升级要显式为之。

### 当前已锁定

| 组件 | submodule 指向 | 说明 |
|---|---|---|
| new-api | `AdrianAndroid/new-api` @ `v1.0.0-rc.52`（分支 `lattice`） | 与线上 `newapi.zhaojian.xin` 同版本；`upstream` 已配置为 QuantumNous |
| langfuse | `AdrianAndroid/langfuse` @ `v3.227.1`（分支 `lattice`，浅克隆） | `upstream` 已配置为 langfuse/langfuse；浅克隆，升级前需 `git fetch --unshallow` |
| OpenViking | `AdrianAndroid/OpenViking` @ `1e21e53`（分支 `lattice`） | `upstream` 已配置为 volcengine/openviking |

## 5. 端口分配

| 端口 | 服务 | 说明 |
|---|---|---|
| 8099 | shuttle | 只在内网与隧道内可达 |
| 8090 | OpenViking | 已有服务 |
| 3000 | Langfuse Web | |
| 3030 | Langfuse Worker | 可选，与 web 同镜像不同角色 |

端口选择原则：避开 1Panel 已占用段，避开常见开发端口（3000 已被 Langfuse 占，注意与其他项目冲突）。

## 6. 健康检查

- shuttle：`GET /health` → 200，body 含各下游状态。
- new-api 探活：20s 周期、300ms 超时，连续 2 次失败判 dead。
- 探活地址用内网 IP 或隧道内域名，**不要走公网**，避免把外部 DNS 与证书链路卷进可用性判断。

## 7. 待确认

- ~~线上 new-api 的真实部署位置尚未核实~~ → **已确认（2026-12-02）：new-api 在阿里云 ECS，其余服务（shuttle / Langfuse / OpenViking）全部在台式机。**
- 台式机从笔记本侧 22 端口不可达，需在同一内网或经 VPN 才能运维。
- `openviking.zhaojian.xin` 根路径有 basic auth，与 API 的 Bearer 鉴权是两套，配置时别混。

## 8. 跨机拓扑与暴露面

只有 new-api 在公网机器上，其余都在台式机（NAT 之后）。因此全网只有一个洞，且由台式机主动打出。

```
阿里云 ECS                        台式机（NAT 后）
┌─────────────┐                  ┌──────────────────────┐
│ new-api     │   frp 隧道        │ shuttle  :8099     │
│ ────────────┼─────────────────▶│   ├─▶ Langfuse :3000 │
│ frps        │   frpc 主动连出    │   └─▶ OpenViking :8090│
└─────────────┘                  └──────────────────────┘
       ▲
       │ 浏览器（仅 Langfuse UI 需要）
```

### 8.1 shuttle 不暴露公网，因此不需要域名

frps 把代理监听地址绑到回环（新版本用 `proxyBindAddr = "127.0.0.1"`，老版本用防火墙兜底），于是：

- ECS 上只有本机进程能连 `127.0.0.1:8099`，外网扫不到；
- new-api 的 `LANGFUSE_OTLP_URL` 直接写 `http://127.0.0.1:8099/v1/traces`；
- 不需要域名、证书、IP 白名单、共享 token——网络层已经隔开。

**不要**在 openresty 上给 shuttle 加路径反代，也不要在 frps 上把 8099 绑到 `0.0.0.0`。那条路会把一个无鉴权端点变成公网可写的入口。

### 8.2 只有 Langfuse 需要域名

因为它要给人看。做法与 OpenViking 相同：`langfuse.zhaojian.xin` → frp http 隧道 → 台式机 `:3000`，前置 openresty + basic auth。

### 8.3 连接形态

frp 隧道是唯一的长连接（frpc 主动连出，自带心跳与重连）。业务上是两条短 HTTP：

| 链路 | 请求 | 频率 | 超时 | 失败 |
|---|---|---|---|---|
| 数据面 | `POST /v1/traces` | 每次调用 | 2s | 计数后丢弃 |
| 控制面 | `GET /health` | 20s | 300ms | 连续 2 次 → dead |

new-api 的请求协程只做非阻塞入队，导出在后台 goroutine 完成，**用户响应不等采集**。

### 8.4 三个丢数据的口子

| 位置 | 触发 | 计数在哪 |
|---|---|---|
| new-api 的 BatchProcessor 队列满 | 洪峰 | new-api |
| 隧道中断 | 台式机关机 / 家宽断网 | new-api |
| shuttle 的 channel 满 | Langfuse 慢、worker 堵塞 | shuttle `/metrics` |

三处都必须「满即丢 + 计数」，任何一处反压到请求路径，都违背旁路的前提。

### 8.5 待实测

- 探活 300ms 超时是**跨公网 + frp** 的，首周要实测；不够就放到 500ms。
- 家宽上行带宽决定 Langfuse 大列表的浏览体验。

## 9. 测试环境（2026-12-02 实测，全台式机）

线上是「new-api 在 ECS、旁路在台式机」。测试期反过来：**所有服务都在台式机 `192.168.2.2` 上**。这是临时拓扑，不是成品架构，别按它推断线上形状。

### 9.1 分工

| 机器 | 角色 |
|---|---|
| 台式机 `192.168.2.2` | 全部：new-api（两个实例）、shuttle、Langfuse、OpenViking、MinIO |
| Mac mini | 只做开发机，不参与测试拓扑 |

选全放一台的理由：

- 不用起 Colima，省 4GiB 内存与一层虚拟网络的延迟噪声；
- new-api → shuttle 走 `127.0.0.1`，排障时不必先分网络；
- 日志集中在一处，`docker ps` + `journalctl` 就能看全链路。

台式机实测：4 核 / 15GB（可用 10GB），`/` 剩 117G，`/data` 剩 510G。

### 9.2 两个 new-api 实例

| 实例 | 镜像 | 端口 | 用途 |
|---|---|---|---|
| `newapi-dev` | `newapi-dev:local` | `53000` | 埋点开发、日常联调。前端 Vite 在 55173/55174 |
| `new-api` | 官方 `v1.0.0-rc.52` | `3000` | 覆盖安装 A/B（变更 006）。**不能拿 dev 实例当基线**——它的代码一直在变 |

两个实例各自带 Postgres + Redis，互不影响。

### 9.3 端口

| 服务 | 端口 | 说明 |
|---|---|---|
| new-api（A/B） | `3000` | 上游改成 `https://newapi.zhaojian.xin` |
| newapi-dev | `53000` | 埋点开发 |
| shuttle 采集 | `8099` | 仅回环/内网 |
| shuttle 面板 | `8098` | 仅内网 |
| Langfuse Web | `3001` | 避开 3000，防止与 new-api 看混 |
| Langfuse ClickHouse | `8123` | **不发布原生 9000**，与 MinIO 撞 |
| Langfuse Postgres | `5432` 仅回环 | Supabase 的库走 54322–54324，不冲突 |
| OpenViking | `1933` | systemd `openviking.service`，已在运行 |
| MinIO | `9000/9001` | 复用 `tsdd-minio`，Langfuse 只加独立 bucket |

### 9.4 存储

- **MinIO 复用，不另起。** 在 `tsdd-minio` 里新建 `langfuse` bucket + 仅对该 bucket 有权限的 access key。省一个进程（约 200–300MB）。
- **前提**：共用磁盘意味着无上限增长会和悟空IM 抢盘，所以 Langfuse 的保留期必须先定（建议 30 天）。
- ClickHouse 数据目录放 `/data`，容器内存上限 2GB。

### 9.5 跨机场景必须模拟

全放一台机器，线上那些跨机故障就都不会自然发生了。它们不能因此被跳过，用 `tc` 补：

```bash
sudo tc qdisc add dev lo root netem delay 30ms 10ms loss 1%
```

要补的验证：探活 300ms 超时是否够用、隧道中断后的 dead 判定、下游消失时的丢弃计数。`tc` 比真跨机更可控——真跨机的公网抖动没法调，这个能调。

### 9.6 时间窗与已知边界

- 台式机每天 00:00 关机、次日 06:00 开机。跨服务测试只能白天做；夜间正好验证降级路径。
- 不做域名，全部走 `192.168.2.x`，明文 HTTP。
- Langfuse 明文 prompt 的 TTL 与磁盘估算**仍然空缺**，是复用 MinIO 的前置条件。
- 本机 new-api 的数据库**无备份**，回滚等于删卷重建（见变更 006）。

## 10. shuttle 实际运行形态（2026-12-02 已落地）

### 10.1 两个端口

| 端口 | 用途 | 暴露 |
| --- | --- | --- |
| `8099` | OTLP/HTTP 采集，只挂 `/v1/traces` 与 `/health` | 内网，new-api 直连 |
| `8098` | 面板 `/`、`/metrics`、`/api/snapshot`、`/api/logs`、`/health` | 内网，浏览器直开 |

**为什么不合并成一个端口**：采集口无鉴权，面板要给人看。一旦合并，任何"为了打开面板"做的反代都会顺带把无鉴权写入口暴露到那个反代能到的地方。分开之后，面板可以独立加 token（`LATTICE_UI_TOKEN`）、独立挂反代，采集口永远只在容器网络里。

### 10.2 容器

- 镜像双 target：`prod`（静态二进制 + alpine，非 root 10001，只读根文件系统）、`dev`（golang 镜像 + `go run`，源码挂载改完即生效）。
- 健康检查用镜像自带的 `shuttle healthcheck` 子命令，不依赖 curl —— 精简镜像里没有 curl 是常态。
- 构建不依赖代理：`GOPROXY=https://goproxy.cn,direct`，基础镜像走台式机已配的 `docker.1ms.run` 等镜像源。

### 10.3 实测结论（台式机 192.168.2.2）

| 场景 | 结果 |
| --- | --- |
| 正常转发 | `received` 与 `forwarded_ok` 同步增长，Langfuse 里 `sessionId` 正确聚合成会话，`gen_ai.*` 属性原样保留 |
| 停掉 Langfuse | 三个请求全部返 **200**；`forwarded_failed` +3，下游状态 2 次失败后转 `dead`，`/health` 仍 200 |
| 恢复 Langfuse | 连续 2 次成功后状态自动回 `alive`，无需重启 shuttle |
| 退出 | 503 → 关 listener → 冲刷队列，在途批次不丢 |

**未做**：`tc netem` 抖动与丢包下的 2s 超时行为、长时间压测下的内存曲线。这两项在压测变更（001）里做。

### 10.4 起停

```bash
cd ~/code/lattice/shuttle/deploy/compose
docker compose up -d --build     # 首次或改代码后
docker compose logs -f           # 日志（同时可在面板上看）
docker compose down
```

Langfuse 那套在 `/data/lattice/langfuse/docker-compose.yml`，独立起停，互不影响。首次启动时 web 会跑 425 条迁移，约 1–2 分钟；**迁移中途被杀会留下 failed migration，只能清库重来**（测试环境可直接 `rm -rf pgdata`）。

## 11 new-api 埋点（变更 007）

网关侧不发假数据：span 由 new-api 自己在真实转发结束后吐出，代码见 `integrations/newapi/`。

### 11.1 形态

- 新增 `pkg/latticetrace`，`RecordRelay` 只做「组 JSON + 非阻塞入队」，队列满即丢并计数。
- `controller/relay.go` 的 `Relay()` 在 `GenRelayInfo` 成功后挂 `defer`，读最终 `newAPIError` 与耗时。
- 传输用 **OTLP/JSON**（`application/json`），不引入 protobuf 依赖，shuttle 用 protojson 解码。
- `LATTICE_TRACE_ENDPOINT` 为空时整包 no-op，网关行为与未部署时一致。

### 11.2 台式机实测链路

```
浏览器/curl → 台式机 new-api(:53000) → 云端 https://newapi.zhaojian.xin → 真实模型
                     └─ OTLP/JSON → shuttle(:8099) → Langfuse(:3001)
```

实测一次真实请求（模型 `ark-code-latest`，prompt 56 / completion 407 tokens，13.1s）：

| 观察点 | 结果 |
| --- | --- |
| 网关响应 | 200，返回真实模型回答 |
| shuttle 计数 | `received` 6→7，`forwarded_ok` 3→4，`dropped` 0 |
| Langfuse trace | `chat ark-code-latest`，`sessionId=lattice-real-1`，带 request id / token id / channel id / 状态码 / 耗时 |
| 停 shuttle 再发请求 | 仍然 200，网关不受影响（fail-open 实测） |

### 11.3 构建注意

- `main.go` 用 `go:embed web/default/dist` 与 `web/classic/dist`，**没有前端产物就编译不过**。默认控制台 `cd web/default && bun run build`；`web/classic` 在 `date-fns` 子路径导出上报错，测试机直接把 `default/dist` 复制成 `classic/dist` 顶上。
- 源码目录不是 git 仓库（容器里挂载卷）时要加 `-buildvcs=false`，否则报 `error obtaining VCS status`。
- 容器 `newapi-dev` 默认命令是 `sleep infinity`，Go 与 GOPROXY 都在环境里，`docker exec ... sh -c "go build ..."` 即可；**不要用 `bash -lc`**，登录 shell 会把 PATH 冲掉。
- 渠道若直接写库，`abilities` 表必须同步插入，否则 `InitChannelCache` 会 panic（`assignment to entry in nil map`）。

---

## 12 公网域名（2026-12-03）

三个域名都指向阿里云 ECS `8.152.204.58`，ECS 上由 openresty（443，配置在 `/opt/1panel/www/conf.d/`）反代到 frp 隧道端口，再回到台式机。仓库 `deploy/aliyun/` 里存了站点配置原件。

| 域名 | 反代目标 | 鉴权 |
| --- | --- | --- |
| `shuttle.zhaojian.xin` | 阿里云 `127.0.0.1:50002` → 台式机 `8098` | HTTP Basic `zhaojian` / `zhaojian`（面板本身 `auth=false`，靠 nginx 兜住） |
| `langfuse.zhaojian.xin` | 阿里云 `127.0.0.1:50003` → 台式机 `3001` | Langfuse 自带登录（`admin@lattice.local` / `lattice12345`） |
| `openviking.zhaojian.xin` | 阿里云 `127.0.0.1:50001` → 台式机 `1933` | Studio 走 Basic Auth，`/api`、`/mcp` 走 api_key（沿用旧配置） |

### 12.1 新增一条隧道的固定动作

1. 台式机 `frpc.toml` 加代理段（`localPort` 指向本机服务，`remotePort` 取 5000x），`docker restart frpc`；
2. ECS 上 `certbot certonly --standalone -d <域名> --pre-hook "docker stop nginx" --post-hook "docker start nginx"`；
3. deploy hook 拷证书到 `/opt/1panel/apps/openresty/openresty/conf/ssl/<名>/` 并 reload openresty；
4. 写 `/opt/1panel/www/conf.d/<域名>.conf`（443）与 `/opt/nginx/conf.d/<域名>.conf`（80 → 301）；
5. 把隧道端口加进 `/etc/systemd/system/lattice-tunnel-fw.service`，只允许 `127.0.0.1` 访问。

### 12.2 两个坑

- **`NEXTAUTH_URL` 必须是公网域名**。原来写的是 `http://192.168.2.2:3001`，从公网登录会在回调时跳回内网 IP；已改成 `https://langfuse.zhaojian.xin` 并重建 `langfuse-web`/`langfuse-worker`（`/data/lattice/langfuse/docker-compose.yml`）。
- 台式机上 `docker compose up -d lf-web` 报 `no such service`——服务名是 `langfuse-web`，且 `NEXTAUTH_URL` 改完要连带 worker 一起 recreate。

### 12.3 验证（本机公网侧实测）

```
http://shuttle.zhaojian.xin      → 301
https://shuttle.zhaojian.xin     → 401（无 Basic）
https://shuttle.zhaojian.xin  -u zhaojian:zhaojian → 200，/api/snapshot 返回真实计数
https://langfuse.zhaojian.xin    → 200；NextAuth 登录 302 + session-token，/project/lattice-shuttle/traces 200
https://langfuse.zhaojian.xin/api/public/traces  → 真实 trace（Basic: pk-lf-lattice / sk-lf-lattice）
```

## 13. OpenViking 双写（shuttle 第二路下游）

shuttle 现在有两路下游：Langfuse（原始 OTLP 透传）+ OpenViking（每条 span 落一份资源）。

### 13.1 拓扑与配置

```
new-api(阿里云) --OTLP/JSON--> shuttle(台式机 :8099) --+--> Langfuse  :3001  /api/public/otel/v1/traces
                                                    +--> OpenViking :1933 /api/v1/content/write
```

shuttle 侧环境变量（`deploy/shuttle.env`，不入库）：

| 变量 | 值 |
| --- | --- |
| `OPENVIKING_URL` | `http://192.168.2.2:1933` |
| `OPENVIKING_API_KEY` | 用户 key（**root key 不能访问数据接口**，会报 `PERMISSION_DENIED`） |
| `OPENVIKING_URI_PREFIX` | `viking://resources/lattice/traces` |
| `OPENVIKING_PROCESSING_MODE` | `vectors_only` |
| `OPENVIKING_WAIT` | `false` |

资源路径：`viking://resources/lattice/traces/<UTC 日期>/<traceId>-<spanId>-<spanName>.md`，正文只有元数据（model、usage、group、token/user/channel、延迟、状态），不含 prompt 与回答正文。

### 13.2 两个必须知道的坑

- **OTLP/JSON 的 traceId 是十六进制字符串**，而 `protojson` 把 `bytes` 字段按 base64 解，直接解会得到错的 id；shuttle 这一路对手写 JSON 解析，protobuf 输入仍走 `proto.Unmarshal`。
- **自激回路**：OpenViking 的文本嵌入走 `https://newapi.zhaojian.xin/v1`，如果把它自己的 embedding 调用也写成资源，就会「写一条 → 嵌一次 → 产生新 span → 再写」无限放大。shuttle 按模型名过滤 `embedding`/`embed` 的 span，只对非嵌入调用落库。**完整复盘、30 秒判别步骤、残留风险与事故清理 SOP 见 shuttle 仓库 `docs/troubleshooting.md`**（2026-12-03 复测：10 次 embedding → Langfuse +10、OpenViking +0、资源数 304→304）。

### 13.3 验证（真实流量）

```
POST https://newapi.zhaojian.xin/v1/chat/completions（云端令牌 + ark-code-latest）→ 200
shuttle /api/snapshot → exporters: langfuse 22/0 · openviking 1/0
Langfuse  /api/public/traces → chat ark-code-latest，sessionId=lattice-final-check
OpenViking fs/ls viking://resources/lattice/traces/2026-12-02 → <trace>-<span>-chat-ark-code-latest.md（609B）
资源数在 50s 内保持稳定，确认回路已断
```

## 14. new-api 内的 shuttle 连接配置页（2026-12-03）

配置不再只躺在环境变量里：**系统设置 → Operations → Lattice 追踪** 可改端点、开关、队列容量、上报超时、服务名，保存即生效（`option` 表 + `atomic.Pointer` 快照热切换），不重启容器。

- 接口（全部 root 权限）：`GET/PUT /api/lattice/trace/config`、`GET /api/lattice/trace/status`、`POST /api/lattice/trace/probe`
- 配置键：`LatticeTrace.{Enabled,Endpoint,QueueSize,TimeoutMs,ServiceName,AuthUser,AuthPass,AuthToken}`；未配置的键回落 `LATTICE_TRACE_*`
- 状态：发送/失败/丢弃、队列水位、最近成功时间、最近错误、耗时 p50/p95；进程内统计，重启清零
- 鉴权字段（Basic / Bearer）已预留，shuttle 的 ingest 端**尚未**启用校验，填了只影响出站请求头
- 不做采样：采样会给每条请求加一次原子操作，按"不影响性能"的约束放弃

实测（2026-12-03，`v1.0.0-rc.52-lattice`）：

```
GET  config            → 200，endpoint=http://172.17.0.1:50004/v1/traces
PUT  enabled=false/true → stats.enabled 立即跟随，无重启
POST probe             → 200 / ok / 12ms
真实 chat              → sent 递增、failed=0、last_success_at 更新
shuttle metrics        → received 792 / forwarded_ok 1112 / dropped 0 / failed 0
A/B 300×2（404 快路径） → 关 p50 9.82ms / 开 p50 9.59ms（差值在噪声内）
```

代码以补丁形式归在 `patches/new-api-lattice/lattice-trace.patch`（基线 `04dfcbb71`），升级上游时按该目录 README 重打。ECS 保留替换前二进制 `/opt/new-api-lattice/bin/new-api.bak-20261203-093339`。

## 15. shuttle 面板设置页（2026-12-03）

把「运行期策略」从环境变量里拆出来：面板右上角 **⚙ 设置**（`/settings.html`）提供 OpenViking / Langfuse 两个独立面板，改地址、密钥、写入模式、排除规则，**保存即生效，不重启容器**。

- 代码：`shuttle` 仓库（变更 009），提交 `9560c75`、`5434fca`
- 配置：容器内 `/data/settings.json`（0600，明文密钥），审计 `/data/audit.jsonl`；宿主路径 `~/code/lattice/shuttle/deploy/data`
- 生效：`atomic.Pointer` 快照，导出器每批读一次；`kill -HUP` 可手工重载；在途批次用旧值发完
- 写保护：查看口令之外额外要求 `X-Write-Token`；取令牌 `docker exec lattice-shuttle shuttle token`
- 排除规则：`embed`/`embedding` 锁定不可删，可追加（挡 `bge-m3` 这类名字不含 embed 的向量模型）
- 探活只读：OpenViking 只打 `/health`，不写资源；Langfuse 打 `/api/public/health`
- 不做自动回滚：错配置在面板上持续告警，不静默改回去

实机验证（2026-12-03，台式机 `lattice-shuttle`）：

```
GET  /api/settings                → 200，两路均启用，密钥仅返回「已设置」
PUT  无 X-Write-Token             → 401
PUT  同值保存 / reset             → 200，来源标记在「已覆盖 / 默认」间正确切换
POST /api/settings/probe          → openviking 200（/health）· langfuse 200
真实 span（embedding + 普通各一条） → received 2 / forwarded_ok 3 / failed 0 / dropped 0
                                     openviking excluded_total=1（doubao-embedding 被挡）
重启容器                          → settings.json 保留，配置仍生效
```

一个说明：设置页**不涉及** OpenViking 自己的 embedding 上游——那才是自激回路的根，改排除规则只能挡住「shuttle 把 embedding span 写进 OpenViking」这一侧。

## 16. shuttle 面板新增「到达流水」（2026-12-03）

队列深度那条线在健康时恒为 0（worker 一取就走），24 分钟跑了 12 批，面板上看起来什么都没发生。为此补上**到达侧**观测，同样一屏搞定：

- **消息大小 · 最近 1000 条**：按消息追加，一根柱 = 一批到达，柱高 = body 字节数；
- **到达间隔 · 距上一条**：这条距上一条多少秒，低而平=来得密，突然下坠=来了一波，一直很高=真的没流量。

实现要点：`internal/arrivals` 一个 1000 条的定长 FIFO（约 24KB，满了覆盖最老的，不落盘，重启清零）；`ingest` 在解包成功后推一条，临界区只有一次结构体拷贝，**不丢样**，所以图上条数恒等于累计 `received`。`/api/snapshot` 多返回 `arrivals{capacity,filled,samples}`，`/metrics` 多一行 `shuttle_received_bytes_total`。

验收口径：卡上必须常驻「已填充 x/1000」与「覆盖多久」——刚启动左侧空白是没攒满，不是故障；高流量下 1000 条可能只覆盖几秒，这是 FIFO 的必然结果。

变更文档见 shuttle 仓库 `openspec/changes/archive/2026-12-03-010-arrival-trace/`。

**悬停看单条**（011）：两张卡都支持鼠标悬停——柱子变亮并画竖向基准线，浮层给出第几条、毫秒级到达时间、字节数（含精确 B）、到达时队列深度；间隔卡额外给「距上一条」多少秒。浮层 `pointer-events:none`，靠右/下边自动翻转，不会挡手。浮层再给一段**对话摘要**（≤520 字符，提问 → 回答 → 元数据）：JSON（new-api 实际发的）按字段提炼成 `service.name=new-api · gen_ai.request.model=… · span=chat`，见 014；protobuf 取可打印连续段并用 ` | ` 连接（012）。

面板标签页图标（013）：`shuttle/internal/dashboard/web/favicon.svg`，深色圆角底 + 蓝色梭形 + 引线；由 `embed web` 直接服务，`/favicon.svg` 返回 `image/svg+xml`，换图标只需替换该文件并重建镜像。

## 17. new-api 正文镜像（2026-12-03）

007 的「不含正文」约束已被用户显式推翻：**经过 new-api 的请求体与响应体也镜像一份给 shuttle**，
一个发上游、一个发采集端，网关侧只搬字节、不解析。

- 开关：`LatticeTrace.CaptureBody`（默认开）、`LatticeTrace.BodyMaxKB`（默认 16，上限 64）；
  环境变量 `LATTICE_TRACE_CAPTURE_BODY` / `LATTICE_TRACE_BODY_MAX_KB`；也可 `PUT /api/lattice/trace/config`
- 请求体：收尾时 `BodyStorage.NewReader()` 独立游标，只读上限字节，不动原游标
- 响应体：`latticetrace.CaptureWriter` 套一层 `gin.ResponseWriter`，原样写回 + 限长 memcpy；
  realtime 格式不套（会 hijack），向量模型跳过（响应是浮点数组）
- 属性名：`lattice.request_body` / `lattice.response_body`，超限尾部标 `...(truncated NB)`
- shuttle 侧（变更 015）从这两份正文里提炼「提问 / 回答」，浮层顺序：提问 → 回答 → 元数据
- 二进制：交叉编译 `GOOS=linux GOARCH=amd64`，替换 `/opt/new-api-lattice/bin/new-api` 后 `docker restart new-api`；
  替换前留 `new-api.bak-<时分秒>`

## 18. 渠道 × 模型用量统计（2026-12-03）

需求：在 Lattice 观测链路里看到**每个渠道、每个模型**的 token 消耗与排行，且不能拖慢 new-api。

数据两条腿，互不依赖：

1. **实时**：new-api 埋点 span 新增 `lattice.channel_name` / `lattice.upstream_model` / `lattice.quota`，
   并把此前从未赋值的 `OutputTokens` 补上；shuttle 在 `internal/ingest` 解包时顺手抽取写盘，无脑转发。
2. **回补**：new-api 新增只读导出接口 `GET /api/lattice/usage/export`（游标分页、Bearer 令牌、`logs.type=2`、LEFT JOIN 渠道名），
   shuttle 手动按钮或每日 03:10 拉一次，按 `request_id` 去重入库（72h TTL，40 万条上限）。

new-api 侧只加字段和一个只读接口，不改业务逻辑。`quota` 与 `completion_tokens` 在**文本计费结算完成处**
（`service/text_quota.go` `PostTextConsumeQuota` 的 `SettleBilling` 之后）写入 gin.Context；
embedding / 图像等没有 ctx 的路径，由 `postConsumeQuotaWithResult` 把额度挂在 `relayInfo.LatticeQuota` 上兜底。

shuttle 侧 `internal/usage` 纯 Go、无数据库、无新依赖：按天 JSONL（UTC+8 日切）、4096 缓冲 + 1s/512 行 flush、
满了丢弃计数、按月区间聚合出「渠道 / 模型 / 渠道×模型 / 趋势 / 非 chat 单列」。同一「渠道 × 模型」下出现过的
上游模型合并成一条展示串（超过 3 个折叠为「等 N 个」）。

口径（用户拍板）：非 chat 单列默认折叠；请求数按 `request_id` 归并、重试单列；流式缺 usage 标「未知」不估算；
自然月区间；只显示 `quota` 原值不做金钱折算；永久保留；不做 CSV 导出。

页面：`http://192.168.2.2:8098/usage.html`（首页 📊 用量）。概览 + 渠道排行 + 模型排行 + 渠道×模型明细（可排序）+
非 chat 折叠区 + 「同步」按钮（需 `X-Write-Token`，前端取 `sessionStorage['shuttle_write_token']`，设置页填写）。

对账：`/api/usage?from=2026-11&to=2026-12` 的 totals 与 ECS `logs` 表 `sum(prompt_tokens)/sum(completion_tokens)/sum(quota)` 一致
（2026-12-03 全量 2401 条：4,165,105 / 1,006,896 / 607,487,356）。

变更文档：lattice `openspec/changes/019-usage-attrs/`、shuttle `openspec/changes/016-usage-stats/`。
