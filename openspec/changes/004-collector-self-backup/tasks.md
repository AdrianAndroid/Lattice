# 任务：collector 里的备份开关

全部是**新增文件**，不改 002 已有的任何一行。**当前未开始。**

## 1. 配置

- [ ] `internal/config` 增加四个字段：`AdminToken`、`BackupScript`、`BackupConf`、`BackupTimeout`
- [ ] 校验：`BackupScript` 非空但文件不存在时，启动只打警告，不阻止启动

**验证**：不设 token 时启动，日志里有一条「admin 端点未启用」。

## 2. Runner

- [ ] `internal/admin/backup/runner.go`：单飞锁、`exec.CommandContext`、`Setpgid`、64 KiB 环形缓冲
- [ ] 退出码映射：0 → `success`，其余 → `failed`（不翻译具体含义）
- [ ] 超时后杀进程组，返回 `failed` 并记 `timeout` 原因

**验证**：假脚本 `sleep 999` + 1s 超时，进程组无残留（`ps` 里查不到）。

## 3. HTTP 层

- [ ] `internal/admin/backup/handler.go`：三个端点，token 校验，Origin 同源校验
- [ ] 未配 token 时完全不注册路由
- [ ] 脚本缺失 → 503 且 body 带期望路径

**验证**：`curl -i` 逐条核对 202 / 409 / 401 / 403 / 503 / 404。

## 4. 页面

- [ ] `internal/admin/backup/page.go`：内联 HTML + CSS + 20 行 JS，按钮 + 2s 轮询
- [ ] 失败时展开 `tail`，不折叠

**验证**：浏览器实际点一次，能看到退出码和最后几行日志。

## 5. 联调

- [ ] 指向真实的 `scripts/backup/lattice-backup.sh`，用 `DRY_RUN=1` 跑一次
- [ ] 备份运行中并发压 `POST /v1/traces`，P99 与基线对比

**验收门槛**：`proposal.md` 五条全过。

## 6. 收尾

- [ ] `docs/backup.md` 加一节「网页按钮」，写清 token 怎么设、为什么默认关闭
- [ ] `vendor` 无关；`deploy/systemd` 给 collector 单元补 `PATH` 说明
- [ ] 提交后推送

## 明确不做

WAL、持久化队列、备份逻辑搬迁、S3、权限体系、历史记录列表。
