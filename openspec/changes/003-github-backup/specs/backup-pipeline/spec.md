## ADDED Requirements

### Requirement: 一致性导出

备份 SHALL 通过后端自身的导出接口获得一致性快照，SHALL NOT 直接复制运行中的数据目录或数据库卷。

#### Scenario: OpenViking 备份
- **WHEN** 备份任务运行且 OpenViking 可达
- **THEN** 调用 `ov backup` 生成 `.ovpack`
- **AND** 文件非空且能被解包校验
- **AND** 不在备份期间对数据目录做任何写操作

#### Scenario: 后端不可达
- **WHEN** OpenViking 未启动或拒绝连接
- **THEN** 本次备份失败，以非零码退出
- **AND** 不生成任何替代性的"裸拷"备份

### Requirement: 默认加密

备份产物 SHALL 在离开本机前完成加密；未配置任何加密手段时 SHALL 拒绝运行。

#### Scenario: 无加密可用
- **WHEN** `age`、`gpg` 均不可用且未提供备份口令
- **THEN** 脚本以非零码退出，不产生提交
- **AND** 日志明确说明缺少加密手段

#### Scenario: 提供口令
- **WHEN** 提供了备份口令
- **THEN** 产物使用对称加密，口令经环境变量传递
- **AND** 口令不出现在进程命令行与仓库任何文件中

#### Scenario: 显式明文
- **WHEN** 设置了 `LATTICE_BACKUP_PLAIN=1`
- **THEN** 允许明文产物
- **AND** 日志输出显著警告

### Requirement: 原子提交

一次备份 SHALL 要么完整落入仓库，要么完全不可见。

#### Scenario: 中途失败
- **WHEN** 任一产物生成失败或校验不通过
- **THEN** 仓库中不出现该日期的目录
- **AND** 临时目录被清理
- **AND** 退出码非零

#### Scenario: 推送失败
- **WHEN** 提交成功但推送失败（断网、鉴权失败）
- **THEN** 退出码非零并记录原因
- **AND** 本地提交保留，下次运行时重试推送

### Requirement: 有界保留

仓库 SHALL 只保留最近 N 份备份，N 可配置且默认 8。

#### Scenario: 超出保留数
- **WHEN** 备份份数超过 N
- **THEN** 最旧的整目录被删除并提交
- **AND** 较新的 N 份不受影响

### Requirement: 失败可见

备份失败 SHALL 留下可追溯的痕迹：非零退出码 + 带时间戳的日志。

#### Scenario: 定时任务失败
- **WHEN** systemd timer 触发的备份失败
- **THEN** 单元进入 failed 状态
- **AND** `journalctl -u lattice-backup` 可见失败原因
- **AND** 日志文件保留最近一次失败的完整输出

### Requirement: 调度适配关机窗口

定时任务 SHALL 安排在主机开机时段内，并支持错过后补跑。

#### Scenario: 整夜关机
- **WHEN** 主机在计划时间处于关机状态
- **THEN** 开机后 `Persistent=true` 触发一次补跑
- **AND** 不因错过而静默跳过当天
