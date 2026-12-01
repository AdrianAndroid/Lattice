## ADDED Requirements

### Requirement: 单一入口

collector SHALL 只暴露一个 OTLP/HTTP 接收端点 `POST /v1/traces`，所有上游通过同一地址投递。

#### Scenario: 多来源投递
- **WHEN** 两个不同服务向同一端点发送 trace
- **THEN** 均可正常接收
- **AND** 按 span 属性而非来源地址决定分发

### Requirement: 双路分发

collector SHALL 将接收到的 trace 同时投递到 Langfuse 与 OpenViking，两路互不影响。

#### Scenario: 分发到 Langfuse
- **WHEN** 收到一批 span
- **THEN** 以 OTLP/HTTP protobuf 转发到 `/api/public/otel/v1/traces`
- **AND** 携带 Basic Auth 与 `x-langfuse-ingestion-version: 4`

#### Scenario: 分发到 OpenViking
- **WHEN** trace 带有 `session.id`
- **THEN** 提取根 span 的请求与响应，写入 `dbs-<session.id>` 会话
- **AND** 写入后触发 commit，`keep_recent_count` 为 0

#### Scenario: 一路失败
- **WHEN** Langfuse 不可达而 OpenViking 正常
- **THEN** OpenViking 写入照常完成
- **AND** Langfuse 失败计入独立计数，重试耗尽后丢弃该批

### Requirement: 不重复产生消息

同一 trace 的子 span SHALL NOT 额外产生会话消息。

#### Scenario: 含工具调用的调用
- **WHEN** 一次调用内部产生多个子 span
- **THEN** 只取根 span 生成一条 user 与一条 assistant 消息
- **AND** 子 span 仅用于 Langfuse 的观测树

### Requirement: 健康端点语义

`GET /health` SHALL 表示"collector 自身可接收"，而非"下游全部可用"。

#### Scenario: 下游全部不可达
- **WHEN** Langfuse 与 OpenViking 均不可达
- **THEN** `/health` 仍返回 200
- **AND** 响应体列出各下游状态供排查

#### Scenario: 进程关闭中
- **WHEN** 已收到 SIGTERM 并进入冲刷
- **THEN** `/health` 返回非 200，使上游停止投递

### Requirement: 可观测性

collector SHALL 记录接收、转发成功、转发失败、丢弃四类计数，按下游区分。

#### Scenario: 排查丢数据
- **WHEN** 怀疑 trace 缺失
- **THEN** 通过计数即可区分"上游没发""接收后丢弃""转发到某下游失败"
