# 备份触发器

collector 提供一个人工触发的入口，用于立即执行既有的备份脚本，并回显其结果。触发器不承担任何备份语义。

## Requirement: 触发器默认关闭

未配置管理令牌时，备份相关的全部端点不得注册。

### Scenario: 未配置令牌
- **Given** 未设置 `LATTICE_ADMIN_TOKEN`
- **When** 请求 `GET /admin/backup`、`POST /admin/backup`、`GET /admin/backup/status`
- **Then** 三者均返回 404，且不泄露端点存在

## Requirement: 单次运行

同一时刻最多允许一个备份子进程。

### Scenario: 重复点击
- **Given** 一次备份正在运行
- **When** 再次发起 `POST /admin/backup`
- **Then** 返回 409，先前的运行不受影响

## Requirement: 结果如实回显

触发器必须原样透出子进程退出码与日志尾部，不得改写或归纳失败原因。

### Scenario: 脚本失败
- **Given** 备份脚本因推送失败退出码 4
- **When** 查询 `/admin/backup/status`
- **Then** `state` 为 `failed`，`exit_code` 为 4，`tail` 含脚本最后若干行输出

### Scenario: 超时
- **Given** `LATTICE_BACKUP_TIMEOUT=1s` 且脚本执行超过 1 秒
- **When** 触发备份
- **Then** 运行在 1 秒后被终止，状态为 `failed`，且进程组内无残留进程

## Requirement: 不影响转发主链路

触发器的任何行为不得改变接收与转发的延迟或成功率。

### Scenario: 备份运行中压测
- **Given** 一次备份正在执行
- **When** 并发发起 1000 次 `POST /v1/traces`
- **Then** 全部返回 200，P99 与无备份时基线一致，`/health` 仍 200
