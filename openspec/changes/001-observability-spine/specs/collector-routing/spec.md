## ADDED Requirements

### Requirement: 单一入口

collector SHALL 只暴露一个 OTLP/HTTP 接收端点 `POST /v1/traces`，所有上游（当前为 new-api，未来可扩展）通过同一地址投递。

#### Scenario: 多来源投递
- **WHEN** 两个不同服务向同一端点发送 trace
- **THEN** collector 均可正常接收
- **AND** 按 span 属性而非来源地址决定后续分发

### Requirement: 双路分发

collector SHALL 将接收到的 trace 同时投递到 Langfuse 与 OpenViking，两路互不影响。

#### Scenario: 分发到 Langfuse
- **WHEN** 收到一批 span
- **THEN** 以 OTLP/HTTP protobuf 转发到 `/api/public/otel/v1/traces`
- **AND** 携带 Basic Auth 头与 `x-langfuse-ingestion-version: 4`

#### Scenario: 分发到 OpenViking
- **WHEN** span 所属 trace 带有 `session.id`
- **THEN** 提取用户消息与助手回复，写入 `dbs-<session.id>` 会话
- **AND** 写入后触发 `commit`，`keep_recent_count` 为 0

#### Scenario: 一路失败
- **WHEN** Langfuse 不可达而 OpenViking 正常
- **THEN** OpenViking 写入照常完成
- **AND** Langfuse 失败计入独立计数，重试耗尽后丢弃该批

### Requirement: 健康端点语义

`GET /health` SHALL 表示"collector 自身可接收"，而非"下游全部可用"。

#### Scenario: 下游全部不可达
- **WHEN** Langfuse 与 OpenViking 均不可达
- **THEN** `/health` 仍返回 200
- **AND** 响应体中列出各下游状态，供人工排查

#### Scenario: 自身无法接收
- **WHEN** 进程已进入关闭流程
- **THEN** `/health` 返回非 200，使上游尽早停止投递

### Requirement: 可观测性

collector SHALL 记录接收、转发成功、转发失败、丢弃四类计数，可按下游区分。

#### Scenario: 排查丢数据
- **WHEN** 运维怀疑 trace 缺失
- **THEN** 通过计数即可区分是"上游没发""接收后丢弃"还是"转发到某下游失败"
