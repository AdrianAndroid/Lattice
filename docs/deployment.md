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
          │   │  ├─ collector      :8099      │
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

`trace.` 不开公网，因为 collector 的 `/v1/traces` 接收的是**明文 prompt**。它只需要被 new-api 访问，而 new-api 通过 `192.168.2.2:8099` 或隧道内地址直连即可。

## 3. 可用性

台式机每天 **00:00 关机、次日 06:00 开机**，且可能不定时关机。

这意味着：

- 上述三个域名每天有 6 小时不可用，这是**设计内的**，不是故障。
- new-api 的探活会在这段时间判定 collector 为 `dead`，停止投递，06:00 后自动恢复。
- OpenViking 的定时同步任务会在这段时间探测失败并跳过，属于预期。

因此：**任何监控告警都不能以这三个域名的可用性为依据**，否则每晚都会响一次。

## 4. 版本要求

| 组件 | 要求 | 原因 |
|---|---|---|
| Langfuse | ≥ v3.22.0 | OTLP 摄入端点从此版本提供，低于此只能走已废弃的 ingestion API |
| ClickHouse | 随 Langfuse compose 锁定 | 版本不匹配会导致迁移失败 |
| new-api | ≥ v1.0.0-rc.52 | 当前线上版本，埋点基于此代码结构 |
| Go（collector） | 与 new-api 一致 | 复用工具链，不引入第二套 |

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
| 8099 | collector | 只在内网与隧道内可达 |
| 8090 | OpenViking | 已有服务 |
| 3000 | Langfuse Web | |
| 3030 | Langfuse Worker | 可选，与 web 同镜像不同角色 |

端口选择原则：避开 1Panel 已占用段，避开常见开发端口（3000 已被 Langfuse 占，注意与其他项目冲突）。

## 6. 健康检查

- collector：`GET /health` → 200，body 含各下游状态。
- new-api 探活：20s 周期、300ms 超时，连续 2 次失败判 dead。
- 探活地址用内网 IP 或隧道内域名，**不要走公网**，避免把外部 DNS 与证书链路卷进可用性判断。

## 7. 待确认

- ~~线上 new-api 的真实部署位置尚未核实~~ → **已确认（2026-12-02）：new-api 在阿里云 ECS，其余服务（collector / Langfuse / OpenViking）全部在台式机。**
- 台式机从笔记本侧 22 端口不可达，需在同一内网或经 VPN 才能运维。
- `openviking.zhaojian.xin` 根路径有 basic auth，与 API 的 Bearer 鉴权是两套，配置时别混。

## 8. 跨机拓扑与暴露面

只有 new-api 在公网机器上，其余都在台式机（NAT 之后）。因此全网只有一个洞，且由台式机主动打出。

```
阿里云 ECS                        台式机（NAT 后）
┌─────────────┐                  ┌──────────────────────┐
│ new-api     │   frp 隧道        │ collector  :8099     │
│ ────────────┼─────────────────▶│   ├─▶ Langfuse :3000 │
│ frps        │   frpc 主动连出    │   └─▶ OpenViking :8090│
└─────────────┘                  └──────────────────────┘
       ▲
       │ 浏览器（仅 Langfuse UI 需要）
```

### 8.1 collector 不暴露公网，因此不需要域名

frps 把代理监听地址绑到回环（新版本用 `proxyBindAddr = "127.0.0.1"`，老版本用防火墙兜底），于是：

- ECS 上只有本机进程能连 `127.0.0.1:8099`，外网扫不到；
- new-api 的 `LANGFUSE_OTLP_URL` 直接写 `http://127.0.0.1:8099/v1/traces`；
- 不需要域名、证书、IP 白名单、共享 token——网络层已经隔开。

**不要**在 openresty 上给 collector 加路径反代，也不要在 frps 上把 8099 绑到 `0.0.0.0`。那条路会把一个无鉴权端点变成公网可写的入口。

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
| collector 的 channel 满 | Langfuse 慢、worker 堵塞 | collector `/metrics` |

三处都必须「满即丢 + 计数」，任何一处反压到请求路径，都违背旁路的前提。

### 8.5 待实测

- 探活 300ms 超时是**跨公网 + frp** 的，首周要实测；不够就放到 500ms。
- 家宽上行带宽决定 Langfuse 大列表的浏览体验。
