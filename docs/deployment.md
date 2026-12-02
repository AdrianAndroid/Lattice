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

- 线上 new-api 的真实部署位置尚未核实（阿里云 ECS 上的 `newapi-dev` 是 `sleep infinity` 沙箱，库为空；推断在台式机，但未验证）。
- 台式机从笔记本侧 22 端口不可达，需在同一内网或经 VPN 才能运维。
- `openviking.zhaojian.xin` 根路径有 basic auth，与 API 的 Bearer 鉴权是两套，配置时别混。
