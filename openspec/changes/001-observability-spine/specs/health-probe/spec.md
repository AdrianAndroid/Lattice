## ADDED Requirements

### Requirement: 主动探活

网关 SHALL 由自身定时探测 collector 的 `/health`，而非依赖对方向外上报状态。

#### Scenario: 服务进程不存在
- **WHEN** collector 所在主机关机
- **THEN** 网关探测失败并自行标记为不可用
- **AND** 不等待任何来自 collector 的信号

#### Scenario: 探测周期
- **WHEN** 采集已启用
- **THEN** 每 20 秒探测一次，单次超时 300 毫秒
- **AND** 探测使用独立 context，不受任何请求生命周期影响

### Requirement: 三态与防抖

健康状态 SHALL 为 `unknown` / `alive` / `dead` 三态，并通过原子变量发布，读取无锁。

#### Scenario: 启动首次判断
- **WHEN** 网关启动尚未完成第一次探测
- **THEN** 状态为 `unknown`，按可用处理，不提前丢弃数据

#### Scenario: 判定不可用
- **WHEN** 连续两次探测失败
- **THEN** 状态切换为 `dead`

#### Scenario: 恢复
- **WHEN** 状态为 `dead` 且连续两次探测成功
- **THEN** 状态切回 `alive`，恢复投递

#### Scenario: 单次抖动
- **WHEN** 仅有一次探测失败，下一次成功
- **THEN** 状态不发生变化，避免状态反复跳变

### Requirement: 探活是优化而非依赖

健康状态 SHALL 仅用于跳过注定失败的投递尝试，SHALL NOT 作为"服务一定可用"的保证。

#### Scenario: 状态可用但实际失败
- **WHEN** 状态为 `alive` 但本次投递失败
- **THEN** 按普通失败处理并计数，不因状态为 `alive` 而重试等待或延长超时

#### Scenario: 状态不可用
- **WHEN** 状态为 `dead`
- **THEN** 入队前直接跳过，不发起连接

### Requirement: 探活自身不阻塞

探测 goroutine SHALL NOT 影响请求处理，SHALL NOT 因下游长期不可达而持续占用资源。

#### Scenario: 长期离线
- **WHEN** collector 连续离线 8 小时
- **THEN** 探测仍按固定周期进行，不做加速重试
- **AND** 网关侧无错误日志刷屏、无 goroutine 累积
