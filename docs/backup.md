# 备份与恢复

设计取舍见 `openspec/changes/003-github-backup/design.md`。本文只写怎么用。

## 备份什么、不备份什么

| 数据 | 是否备份 | 说明 |
|---|---|---|
| OpenViking（记忆、会话、资源） | ✅ | `ov backup` 导出的 `.ovpack`，含向量 |
| Langfuse Postgres（项目、评分、Prompt） | ✅ | `pg_dump -Fc`，部署后自动生效 |
| 配置（compose、`ov.conf`、env） | ✅ | 按 `EXTRA_FILES` 清单打包 |
| Langfuse ClickHouse（trace 明细） | ❌ | 量级太大，Git 存不下；丢了可接受 |
| new-api 数据库 | ❌ | 另有 `mysqldump` 流程，不在此处 |

## 安装（在跑数据的那台机器上）

```bash
# 1. 配置
mkdir -p ~/.config/lattice
install -m 600 scripts/backup/backup.env.example ~/.config/lattice/backup.env
$EDITOR ~/.config/lattice/backup.env        # 填 BACKUP_REMOTE、LATTICE_BACKUP_PASS、BACKUP_SITE

# 2. 手动跑一次
./scripts/backup/lattice-backup.sh

# 3. 挂定时（只有台式机需要）
sudo cp deploy/systemd/lattice-backup.* /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now lattice-backup.timer
systemctl list-timers | grep lattice
```

为什么是 07:00：台式机 00:00 关机、06:00 开机，备份窗口只能在开机之后。timer 开了 `Persistent=true`，整夜关机错过时会开机补跑一次；`RandomizedDelaySec=900` 避免和开机时的其他任务抢 IO。

## 加密

默认必须加密，三种方式按优先级自动选：

1. `age`（配置了 `AGE_RECIPIENT`）
2. `openssl enc -aes-256-cbc -pbkdf2`（配置了 `LATTICE_BACKUP_PASS`）
3. 都没有 → **脚本拒绝运行**

明文只允许 `LATTICE_BACKUP_PLAIN=1` 显式打开，日志会打警告。

`openssl` 这条路没有认证（无 AEAD），只能靠 `manifest.json` 里的 sha256 发现损坏，不能防篡改。装了 `age` 就切过去。

**口令必须存进密码管理器。** 只存在这台机器上，等于备份和密钥一起丢。

## Langfuse 特别说明

Langfuse **没有**任何"备份到 GitHub"的原生功能，官方只给自建的备份建议（`langfuse.com/self-hosting/configuration/backups`）。四个有状态组件各自的正确做法：

| 组件 | 存什么 | 备份方式 | 我们做不做 |
|---|---|---|---|
| Postgres | 用户、项目、API Key、Prompt 版本、评分、数据集 | `pg_dump -Fc` | ✅ 每天（`LANGFUSE_PG_DSN`） |
| ClickHouse | trace / observation 明细 | `BACKUP DATABASE ... TO S3(...)` 或 `clickhouse-backup` | ❌ 不备份 |
| MinIO | 原始事件载荷、媒体附件 | `mc mirror` 到另一个 S3 | ⏸ 有媒体再开 |
| Redis | 队列与缓存 | 不备份 | ❌ |

三个容易踩的点：

1. **只留 Postgres dump 不够，必须同时留 `.env`**。Langfuse 用 `ENCRYPTION_KEY` / `SALT` 加密库里的敏感字段，没有这两个值，dump 恢复出来也读不了 API Key。`.env` 要进 `EXTRA_FILES`。
2. **`pg_dump` 版本必须 ≥ 服务端版本**。compose 默认 Postgres 17，用 `postgres:17` 的客户端导，别用系统自带的旧版。
3. **ClickHouse 不备份的话，磁盘会一直涨**。数据保留期在 OSS 版属于企业版特性，没有 license 时 trace 永久保留，只能靠磁盘告警兜底。这是刻意的取舍：trace 是"当天或本周要查"的冷数据，长期价值已经由 OpenViking 那侧的记忆沉淀承担。

结论：Langfuse 这一侧备份的是"能重建整个实例的骨架"（Postgres + `.env`），不是"所有历史 trace"。前者几十 MB，后者会炸仓库。

## 恢复

```bash
# 1. 取备份
git clone git@github.com:AdrianAndroid/lattice-backup.git
cd lattice-backup/tdesktop/2026-12-02

# 2. 解密
read -s LATTICE_BACKUP_PASS && export LATTICE_BACKUP_PASS
openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 \
  -pass env:LATTICE_BACKUP_PASS \
  -in openviking.ovpack.enc -out openviking.ovpack

# 3. 校验（对比 manifest.json 里的 sha256）
shasum -a 256 openviking.ovpack

# 4. 导入（目标实例需 root/admin 权限）
ov restore openviking.ovpack --on-conflict skip

# 5. 核对
ov status     # total_message_count 应与备份时一致
```

`--on-conflict skip` 是安全默认：恢复到已有数据的实例时只补缺、不覆盖。

## 保留策略

默认保留最近 8 份，超出部分整目录 `git rm` 后提交。规则按目录数，不按体积，简单可预测。

单份超过 50 MB 时脚本会警告——那时应该关掉 `OV_INCLUDE_VECTORS` 或缩短保留数。

## 出问题怎么看

```bash
tail -50 ~/.local/share/lattice-backup/backup.log   # 脚本日志
journalctl -u lattice-backup -n 100                 # systemd 视角
```

退出码含义：`1` 配置/加密问题，`2` 导出失败，`3` 已有实例在跑，`4` 推送失败（本地提交会保留，下次自动重推）。

## 已知边界

- **GitHub 不是灾备**。仓库被删、账号被封，备份跟着没。要真灾备得另有一份在对象存储或异机磁盘。
- 不备份 trace 明细，所以"三个月前那次调用的完整 prompt"找不回来。
- 按天全量，不做增量。数据大了要改。
- 恢复演练还没做（见 `tasks.md` 第 4 节）。**没演练过的备份不算备份。**
