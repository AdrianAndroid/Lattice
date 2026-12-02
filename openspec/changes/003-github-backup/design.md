# 设计：GitHub 备份机制

## 1. 数据分类与去向

| 数据 | 载体 | 备份方式 | 频率 | 去向 |
|---|---|---|---|---|
| OpenViking 记忆 | 台式机 RAGFS + 向量库 | `ov backup` → `.ovpack` | 每天 | 私有仓库 |
| Langfuse 元数据 | Postgres | `pg_dump -Fc` | 每天 | 私有仓库 |
| Langfuse trace | ClickHouse | **不备份** | — | 丢弃 |
| 配置 | compose / `ov.conf` / env 模板 | 直接文本 | 每天 | 私有仓库（文本，也要加密） |

**`.ovpack` 是 OpenViking 自己的一致性导出**：服务端把当前 account 打包成 restore-only 包，含资源、会话、记忆与（可选）向量。用它而不是 `cp -r` 数据目录，因为运行中的 AGFS 有可能正在写，裸拷会得到撕裂状态。

代价：`include_vectors=0` 时恢复要重算 embedding（走 new-api，花 token 和时间）；`=1` 时包更大、恢复快、离线可用。默认 **`include_vectors=1`**，个人数据量（记忆百来条）下体积可接受。

## 2. 加密：默认必须加密

`.ovpack` 里是全部对话与记忆，`pg_dump` 里有用户与 API Key。GitHub 私有仓库仍是第三方持有，且 Git 历史永久留存——**推上去的每一版都删不干净**。所以：

- 默认路径：`age`（有公钥则用）→ `gpg -c`（有密钥）→ `openssl enc -aes-256-cbc -pbkdf2 -iter 200000`
- 三者都不可用且未设口令 → **拒绝运行**，非零退出。
- 明文只允许显式开关 `LATTICE_BACKUP_PLAIN=1`，且日志里打警告。

已知弱点：`openssl enc` 不提供认证（无 AEAD），坏包只能靠 sha256 清单发现，不能防篡改。这档保护已够对付"仓库被人看到"，不够对付主动攻击者；将来装了 `age` 应切过去。

**口令不入库**：只经环境变量传入（`openssl -pass env:`，不出现在进程命令行）。配置文件 `~/.config/lattice/backup.env` 权限 600，且不在任何仓库里。

## 3. 目录与提交形态

```
lattice-backup/                     ← 私有仓库
├── README.md                       说明与恢复指引
├── tdesktop/
│   ├── 2026-12-02/
│   │   ├── openviking.ovpack.enc
│   │   ├── langfuse-pg.dump.enc
│   │   ├── config.tar.enc
│   │   └── manifest.json           ← 时间、主机、文件名、明文 sha256、大小
│   └── 2026-12-01/
```

按 `站点/日期` 分层：多台机器写同一个仓库时不会互相覆盖（台式机 `tdesktop`、云主机 `vm`）。

**原子性**：先在 `$WORKDIR/staging` 里产完全部产物 + 清单，校验通过才 `mv` 进仓库目录并提交。任一步失败 → 清理 staging、不提交、非零退出。宁可当天没备份，也不要在仓库里留半份看着像完整的备份。

## 4. 保留策略

保留最近 `BACKUP_KEEP`（默认 8）份，超出的整目录 `git rm -r` 后再提交。按目录数而不是按体积，规则简单、可预测。

GitHub 软限制约 1 GB / 仓库、100 MB / 单文件。当前数据量下每份预计几 MB 到几十 MB，8 份远低于上限。若某天单份超过 50 MB，脚本会警告，提示把 `include_vectors` 关掉或缩短保留数。

## 5. 调度

台式机 **00:00 关机、06:00 开机**，所以定时窗口只能是 06:00 之后。

systemd timer：`OnCalendar=*-*-* 07:00`，`Persistent=true`（停机错过则开机补跑一次），`RandomizedDelaySec=900`（避免与开机时的其他任务抢 IO）。不用 cron：cron 在机器整夜关机时**不会补跑**，会静默漏一天。

## 6. 恢复

```
1. 取最近一份
   git clone git@github.com:AdrianAndroid/lattice-backup.git
2. 解密（口令来自密码管理器）
   openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 \
     -pass env:LATTICE_BACKUP_PASS \
     -in openviking.ovpack.enc -out openviking.ovpack
3. 校验
   shasum -a 256 openviking.ovpack   # 与 manifest.json 对比
4. 恢复（目标实例需为 root/admin）
   ov restore openviking.ovpack --on-conflict skip
5. 核对
   ov status   # total_message_count 与备份时一致
```

`--on-conflict skip` 是安全默认：恢复到已有数据的实例时，只补缺、不覆盖。

## 7. 已知边界

- GitHub 只是异地副本，**不是灾备**。仓库被删、账号被封、公司政策变化都会让备份一起消失。真正的灾备要另一份在对象存储或异机磁盘。
- 不备份 ClickHouse trace。这意味着"三个月前那次调用的完整 prompt"永远找不回来——这是刻意的取舍。
- 备份包内容含明文对话，加密口令丢失 = 备份全部作废。口令必须存在密码管理器，不能只存这台机器。
- 脚本按天全量，不做增量。数据大了以后要改成增量，那是另一件事。
