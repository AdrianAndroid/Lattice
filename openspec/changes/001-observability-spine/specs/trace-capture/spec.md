## ADDED Requirements

### Requirement: 采集开关

网关 SHALL 仅在配置了 OTLP 端点时初始化采集；未配置时整个采集子系统不启动，网关行为与未部署 Lattice 时一致。

#### Scenario: 未配置端点
- **WHEN** `OTEL_EXPORTER_OTLP_ENDPOINT` 为空
- **THEN** 不创建 exporter、不启动后台 goroutine、不读取任何额外配置
- **AND** 请求路径上不增加任何函数调用以外的开销

#### Scenario: 配置了端点
- **WHEN** 端点非空
- **THEN** 初始化 SDK 并启动批量处理器
- **AND** 初始化过程不发起任何网络请求，端点不可达不影响启动

### Requirement: 一次调用一个 span

每个经网关转发的请求 SHALL 产生且仅产生一个根 span，覆盖从进入 `Relay` 到响应写完的完整生命周期。

#### Scenario: 非流式请求
- **WHEN** 客户端发起 `POST /v1/chat/completions` 且上游正常返回
- **THEN** span 记录模型名、渠道名、请求正文、响应正文、输入 token 数、输出 token 数、总耗时、HTTP 状态
- **AND** span 在响应写回客户端之后结束

#### Scenario: 流式请求
- **WHEN** 客户端请求 `stream: true`
- **THEN** span 记录完整拼接后的响应正文与首个 token 的到达时间
- **AND** tee 过程不改变转发给客户端的字节流

#### Scenario: 上游报错
- **WHEN** 上游返回非 2xx 或连接失败
- **THEN** span 记录错误状态与错误文本
- **AND** 结束 span 不改变网关原有的错误处理与重试逻辑

### Requirement: 正文字节上限

响应正文的捕获 SHALL 设有硬上限，默认 256 KiB；超过上限后停止累积但继续转发。

#### Scenario: 超大响应
- **WHEN** 上游返回 1 MiB 响应体
- **THEN** 客户端收到完整 1 MiB
- **AND** span 中只保存前 256 KiB，并标记已截断

### Requirement: 采集不阻塞请求

采集的任何环节 SHALL NOT 阻塞或延迟请求处理，也 SHALL NOT 向请求路径抛出错误。

#### Scenario: 队列已满
- **WHEN** 批量处理器队列达到上限
- **THEN** 新 span 被丢弃并计入丢弃计数
- **AND** 请求处理耗时不受影响

#### Scenario: 导出超时
- **WHEN** collector 在 2 秒内未响应
- **THEN** 该批次导出失败并按退避策略重试
- **AND** 请求路径已在此前返回，不受影响
