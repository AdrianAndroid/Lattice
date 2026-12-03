# 019 · 埋点补充用量字段与导出接口

## 为什么

用户要看「哪个渠道、哪个模型消耗了多少 token、排第几」。这部分信息 new-api 自己知道
（`logs` 表每行都有 channel_id、model_name、prompt_tokens、completion_tokens、quota），
但控制台只按模型聚合，没有渠道维度；shuttle 面板也完全没有。

shuttle 已经能收到每次转发的一条 OTLP span，但 span 里缺三样东西：
输出 token、本次扣费额度、渠道名（渠道名在 gin context 里，只是没发出去）。
上游映射后的模型名同样没发。

另外 `logs` 会被手动清理、库会重建，靠读库不是长久之计，需要一个导出接口让
shuttle 的同步按钮回补。

## 做什么

### 1. span 补字段

`RelaySpan` 增加：

- `ChannelName`：`constant.ContextKeyChannelName`，middleware 分发渠道时已写入 context
- `UpstreamModel`：`relayInfo.UpstreamModelName`（映射后真正打到厂商的模型名）
- `Quota`：本次实际扣费额度

`buildPayload` 增加三个属性：`lattice.channel_name`、`lattice.upstream_model`、`lattice.quota`。
`lattice.channel_id`、`gen_ai.usage.input_tokens` 已有，不动。

`OutputTokens` 字段早已存在但一直没赋值，本次补齐。

### 2. 从计费落账处取数

`service/postConsumeQuotaWithResult` 里 `usage.CompletionTokens` 与 `quota` 都在手上，
且带 `ctx`。在此写入两个新 context key，供 relay 的 defer 读取：

- `constant.ContextKeyCompletionTokens`
- `constant.ContextKeyActualQuota`

defer 是最先注册的，结算之后才执行，读得到。

### 3. 只读导出接口

```
GET /api/lattice/usage/export?from=<unix>&to=<unix>&cursor=<id>&limit=<n>
```

- 只取 `logs.type = 2`（消费记录）
- 字段：id、request_id、created_at、channel_id、model_name、prompt_tokens、
  completion_tokens、quota、is_stream、use_time
- 按 id 游标递增分页，limit 默认 500、上限 1000
- 鉴权：独立令牌 `LatticeTrace.SyncToken`（option / env `LATTICE_TRACE_SYNC_TOKEN`），
  与站长登录态无关；未配置令牌时接口直接 403
- 响应附带 `earliest`（库中最早一条的时间），让 shuttle 能提示「源数据最早只有 X」

## 性能边界

- 埋点仍是零解析、零 IO；新增字段都是既有字符串/整数
- 落账处只在 context 写两个值，微观开销
- 导出接口是只读分页查询，走 `logs` 的 created_at/id 索引，不碰转发路径

## 不做

- 不统计失败请求的 token（上游可能已计费，但网关侧没有可用数字）
- 不区分缓存命中 token（new-api 当前不单独记录）
- 不做汇率或金额折算
