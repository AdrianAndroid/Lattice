# 007 任务清单

## 实现

- [x] `pkg/latticetrace/latticetrace.go`：配置读取、有界队列、后台 sender、`RecordRelay` 入口
- [x] `controller/relay.go`：`GenRelayInfo` 成功后挂 defer，读最终 `newAPIError`
- [x] 编译通过（台式机容器内 `go build -buildvcs=false`，134MB 二进制）

## 台式机验证（真实数据）

- [x] 台式机 new-api 源码构建并启动（容器 `newapi-dev` 内运行，端口 53000）
- [x] 渠道指向云端网关 `https://newapi.zhaojian.xin`，令牌 `lattice-test`
- [x] 真实模型调用：`ark-code-latest` 返回真实回答（prompt 56 / completion 407 tokens）
- [x] Langfuse 出现该 trace（`chat ark-code-latest`，session `lattice-real-1`，latency 13.09s）
- [x] shuttle 面板计数同步增长（received 6→7，forwarded_ok 3→4）
- [x] 停掉 shuttle，网关请求仍返回 200（fail-open 实测）

## 遗留

- [ ] 完成 output tokens 采集（当前只从 context 取到 prompt tokens，completion 需从 usage 回填）
- [ ] 补 `openspec/changes/005` 归档（内容已被 002 覆盖）
- [ ] `tc netem` 抖动/丢包与长时间压测（属 002 未勾项）
