# 变更 008：new-api 内的 shuttle 连接配置页

> 状态：**已完成并上线**。目标是在 new-api 控制台里直接管理「往哪发 span、开不开、现在连没连上」，不用再改环境变量重启容器。

## 为什么

007 把埋点跑通后，配置全在 `LATTICE_TRACE_*` 环境变量里：改端点要改 `docker run` 参数、重启容器；断没断只能去 shuttle 面板或 Langfuse 里猜。链路是活的，但看不见、改不动。

## 做什么

在「系统设置 → Operations」新增分区「Lattice 追踪」：

1. **可改且热生效**。端点、开关、队列容量、上报超时、服务名写进 new-api 的 `option` 表，`common.OptionMap` 刷新后由 `atomic.Pointer` 快照切换，不重启。
2. **环境变量兜底**。`option` 里没配的键继续读 `LATTICE_TRACE_*`，存量部署升级后行为不变。
3. **状态可看**。发送/失败/丢弃计数、队列水位、最近成功时间、最近错误、发送耗时 p50/p95，全部进程内统计，重启清零，5 秒轮询。
4. **能探活**。页面上「测试连接」向当前端点发一个空 OTLP batch，直接返回 HTTP 码与往返毫秒。
5. **鉴权字段预留**。Basic / Bearer 可填可存，但 shuttle 的 ingest 端尚未启用校验，填了只影响出站请求头。

## 不做什么

- 不做采样（全量上报）：采样是唯一会给每条请求加原子操作的配置，按"不影响性能"的硬约束放弃。
- 不做模型排除：该能力属于 shuttle 侧（需求 2），已搁置。
- 不动 shuttle 的 ingest 鉴权。
- 不加侧边栏入口：配置页在系统设置里，不新增导航项。

## 成功判定（实测结果）

| 判定项 | 结果 |
|---|---|
| 配置接口可用 | `GET/PUT /api/lattice/trace/config` 200，root 权限 |
| 热开关生效 | PUT `enabled=false` 后 `stats.enabled` 立即为 false，再开回 true，全程未重启容器 |
| 探活 | `POST /probe` 返回 `status=200 ok=true latency=12ms` |
| 真实流量计数 | 一次真实 chat 后 `sent` 递增、`failed=0`、`last_success_at` 更新 |
| 链路完整性 | shuttle `received=792 / forwarded_ok=1112 / dropped=0 / failed=0` |
| 性能 | 404 快速路径 300 次：关闭 p50 9.82ms、开启 p50 9.59ms（差值在噪声内） |

## 落地物

- 代码补丁：`patches/new-api-lattice/lattice-trace.patch`（基线 `04dfcbb71`）
- 部署记录：`docs/deployment.md` §14
- 线上：`https://newapi.zhaojian.xin` → 系统设置 → Operations → Lattice 追踪
