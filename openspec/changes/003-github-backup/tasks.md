# 任务：GitHub 备份机制

## 1. 代码与规格

- [x] 变更提案、设计、规格（本目录）
- [x] `scripts/backup/lattice-backup.sh`：导出 → 加密 → 提交 → 保留
- [x] `scripts/backup/backup.env.example`：配置模板
- [x] `deploy/systemd/lattice-backup.{service,timer}`：07:00 触发、错过后补跑
- [x] `docs/backup.md`：安装与恢复手册

**验证**：`bash -n` 语法通过；对本地裸仓库跑通全流程（含保留清理）。

## 2. 仓库（需要 GitHub 账号操作）

- [ ] 创建**私有**仓库 `AdrianAndroid/lattice-backup`
- [ ] 写入 README，说明这是加密备份、如何恢复
- [ ] 台式机上确认部署公钥对该仓库可推

**验证**：`git ls-remote` 能列出仓库；仓库可见性为 private。

## 3. 台式机安装

- [ ] `install -m 600` 配置到 `~/.config/lattice/backup.env`，填口令与远端
- [ ] 手动跑一次 `scripts/backup/lattice-backup.sh`，确认仓库出现 `tdesktop/<date>/`
- [ ] 安装 systemd unit 与 timer，`systemctl enable --now lattice-backup.timer`
- [ ] `systemctl list-timers | grep lattice` 确认下次触发时间

**验证**：`journalctl -u lattice-backup` 有一次完整成功记录。

## 4. 恢复演练（最重要的验收）

- [ ] 在空实例上 `ov restore <解密后的.ovpack> --on-conflict skip`
- [ ] 核对 `total_message_count` 与备份时一致
- [ ] 记录实际耗时，写回 `docs/backup.md`

**没有做过恢复演练的备份，不能算备份。** 这一条不过，整个变更不算完成。

## 5. 后续

- [ ] 口令存入密码管理器（不在本机单点）
- [ ] 评估是否加第二份异地副本（对象存储）
- [ ] 数据变大后改增量（当前是按天全量）
