# collector 自带备份

collector 必须具备可恢复的本地状态能力，并能把该状态导出自洽、加密、可回放的快照。备份失败不得影响转发主链路。

## Requirement: 接收成功的批次必须可恢复

`POST /v1/traces` 返回 200 的批次，必须已写入本地日志（WAL），进程异常终止后可回放补发。

### Scenario: 崩溃后补发
- **Given** `LATTICE_WAL_MODE=segment`，Langfuse 不可达
- **When** 连续发送 1000 条批次后进程被 `kill -9`，随后重启且 Langfuse 恢复
- **Then** 1000 条批次全部转发成功，`seq` 无缺口，按 trace_id 去重后计数一致

### Scenario: 断口截断
- **Given** 一个末尾字节被截断的 WAL 段
- **When** 服务启动回放
- **Then** 回放止于第一条不完整记录，服务正常启动，已完整记录全部保留

## Requirement: 快照必须是一致切面

备份触发时，服务应在不停止接收的前提下产出一致快照：包内所有段文件在打包期间不可再被写入。

### Scenario: 高并发下的冻结
- **Given** 持续写入且转发 worker 正在消费
- **When** 触发一次备份
- **Then** 包内 `wal.last_seq` 与 `meta.json` 一致，回放后段间无空洞，且冻结期间接收 P99 仍低于 5ms

## Requirement: 死信不自动消失

重试 3 次仍失败或入队超过 24 小时的批次必须移入死信，且不得被自动删除；死信必须包含在每次备份中。

### Scenario: 下游长故障
- **Given** Langfuse 停止响应
- **When** 发送 500 条批次并触发备份
- **Then** 500 条全部进入死信，备份包内死信条数与 `/metrics` 的 `dead_letters` 相等；重启后死信仍在

## Requirement: 备份产物必须加密且自校验

交给任何 sink 之前的产物必须经加密，manifest 必须包含每个文件的 sha256 与来源序列区间。

### Scenario: 明文扫描
- **Given** 一份已生成的备份包
- **When** 对其执行 `strings` 扫描
- **Then** 不含 trace 正文、不含 `sk-lf-` / `pk-lf-` 等密钥片段

## Requirement: 备份失败不污染主链路

备份的任何失败（panic、超时、推送失败、磁盘不足）都必须被隔离，不得导致接收或转发失败、不得让 `/health` 转 503。

### Scenario: 磁盘写满
- **Given** 数据盘剩余空间小于待打包体积的 1.2 倍
- **When** 触发备份并持续接收
- **Then** 本次备份被跳过且 `backup_failed_total` 递增，接收仍返 200，进程存活，无半成品文件残留
