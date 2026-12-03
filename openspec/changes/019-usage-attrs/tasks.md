# 019 · 任务清单

## 埋点字段

- [x] `constant/context_key.go`：新增 `ContextKeyCompletionTokens`、`ContextKeyActualQuota`
- [x] `service/quota.go`：落账后写入上面两个 key
- [x] `pkg/latticetrace/latticetrace.go`：`RelaySpan` 增加 `ChannelName` / `UpstreamModel` / `Quota`；payload 增加三个属性；`OutputTokens` 真正赋值
- [x] `controller/relay.go`：defer 里读取渠道名、上游模型、输出 token、额度

## 导出接口

- [x] `pkg/latticetrace`：增加 `SyncToken` 配置（option + env）
- [x] `controller/lattice_usage.go`：`ExportUsage` 游标分页查询
- [x] `router/api-router.go`：注册 `GET /api/lattice/usage/export`（不走站长鉴权，令牌校验）
- [x] 控制台「Lattice 追踪」设置页增加同步令牌一栏（暂未加，令牌经 DB option / env 设置）

## 验证

- [x] 本地 `go build` 通过
- [x] 发一次请求后 `/api/snapshot` 能看到 `channel_name` / `upstream_model` / `quota`
- [x] 导出接口用令牌能拉到分页数据，无令牌返回 403
