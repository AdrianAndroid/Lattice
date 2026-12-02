## ADDED Requirements

### Requirement: OTLP 接收

collector SHALL 在 `POST /v1/traces` 上接收 OTLP/HTTP 负载，并在成功解码后立即返回 200，不得等待下游导出完成。

#### Scenario: 正常接收
- **WHEN** 发送合法的 `application/x-protobuf` OTLP 请求且队列未满
- **THEN** 200 毫秒内返回 200
- **AND** `received` 计数加一
- **AND** 请求在返回前未被转发（转发在后台进行）

#### Scenario: 解码失败
- **WHEN** body 不是合法的 OTLP protobuf
- **THEN** 返回 400
- **AND** `decoded_failed` 计数加一

#### Scenario: 格式不支持
- **WHEN** `Content-Type` 既非 protobuf 也非 JSON
- **THEN** 返回 415，不尝试猜测格式

### Requirement: 丢弃不反压

collector SHALL 在队列满时丢弃新批次并返回 200，SHALL NOT 以 429/503 让发送方重试。

#### Scenario: 队列已满
- **WHEN** 队列容量耗尽且仍有新请求到达
- **THEN** 新批次被丢弃，`dropped` 计数加一
- **AND** 请求仍返回 200
- **AND** 请求耗时不因队列状态而变化

### Requirement: 原样转发

collector SHALL 将收到的负载字节原样转发给 Langfuse，不得重新序列化。

#### Scenario: 字节保真
- **WHEN** 转发任意合法 OTLP 负载
- **THEN** 上游收到的 body 与发送方提交的字节完全一致
- **AND** `Content-Type` 与发送方一致

#### Scenario: 鉴权与协议版本
- **WHEN** 配齐 public key 与 secret key
- **THEN** 请求携带 `Authorization: Basic <base64(pk:sk)>`
- **AND** 携带 `x-langfuse-ingestion-version: 4`

### Requirement: 健康检查恒可用

`GET /health` SHALL 在运行期间恒返回 200，即使所有下游不可达；仅在关闭流程中返回 503。

#### Scenario: 下游全挂
- **WHEN** Langfuse 连续失败
- **THEN** `/health` 仍返回 200
- **AND** body 中 `downstream.langfuse` 为 `dead`

#### Scenario: 关闭中
- **WHEN** 进程收到 SIGTERM
- **THEN** `/health` 立即返回 503
- **AND** 不再接受新的 `/v1/traces`

### Requirement: 优雅关闭

collector SHALL 在收到 SIGTERM 后冲刷在途批次，最长等待 5 秒，随后退出且退出码为 0。

#### Scenario: 在途批次
- **WHEN** 关闭时队列非空
- **THEN** worker 继续投递直至队列空或超时
- **AND** 超时未发完的部分计入 `dropped`
- **AND** 退出码为 0

#### Scenario: 下游不可达时关闭
- **WHEN** 关闭时下游全部不可达
- **THEN** 不重试轰炸，超时后正常退出
- **AND** 退出码仍为 0
