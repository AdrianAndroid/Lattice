# 任务：collector 自带备份

按顺序执行，每步独立可验证。**当前全部未开始，且必须等 002 的骨架先跑通。**

## 1. WAL 基础

- [ ] `internal/wal/record.go`：`[len][crc32c][seq][payload]` 编解码
- [ ] `internal/wal/segment.go`：段文件创建、追加、seal、按 `min_unacked_seq` 回收
- [ ] `internal/wal/replay.go`：顺序回放，断口处静默截断
- [ ] `internal/wal/meta.go`：`meta.json` 合并写（1s 延迟）、配置指纹

**验证**：单测写入 1000 条 → 回放 1000 条；末尾截 3 字节 → 回放 999 条且不报错。

## 2. 接入接收路径

- [ ] `ingest/handler.go`：解包成功后先 `wal.Append` 再返 200
- [ ] `LATTICE_WAL_MODE` 三档（off/segment/always）落地，`off` 走原内存队列
- [ ] 转发 worker 改为「从 WAL 读 → 发送 → ack 推进 `min_unacked_seq`」

**验证**：`mode=segment` 下接收 P99 与 002 基线对比，增幅 < 0.2ms；`kill -9` 后重启能补发。

## 3. 死信

- [ ] `internal/dlq`：重试 3 次或超 24h 移入 `dead/<date>/`
- [ ] `collector dlq list|requeue|purge` 子命令
- [ ] 死信条数进 `/metrics`

**验证**：停掉 Langfuse 打 500 条，全部进死信；恢复后 `requeue` 能补发且不重复。

## 4. 冻结与打包

- [ ] `internal/backup/freeze.go`：写锁切 active 段，微秒级
- [ ] `internal/backup/pack.go`：tar → age → tmp → fsync → rename
- [ ] `manifest.json` 生成，字段对齐 003（`component`/`profile`/`wal`/`dead_letters`）

**验证**：并发写入下触发冻结，包内 `first_seq`/`last_seq` 与 `meta.json` 自洽。

## 5. Sink 与调度

- [ ] `Sink` 接口 + `local` 实现
- [ ] `git` 实现（复用 003 的 remote，前缀 `collector/`）
- [ ] 调度器：按 `LATTICE_BACKUP_AT`（默认 07:30）触发 + `SIGUSR1` 手动触发
- [ ] 失败重试 3 次退避，磁盘 1.2 倍预检，`/health` 三个新字段

**验证**：本地裸仓库跑通 push；断开远端后本地 outbox 保留，下次连上补推。

## 6. 恢复

- [ ] `collector restore <bundle>`：解包 → 校验 sha256 → 回放到 `wal/` → 启动续传
- [ ] 从零恢复一次，Langfuse 侧按 trace_id 去重后计数与原发送一致

**验收门槛**：`proposal.md` 五条全部满足，尤其第 1、2 条。

## 7. 收尾

- [ ] `docs/backup.md` 增一节「collector 自备份」，写清它和 003 的分工
- [ ] ADR 补一条：为什么推翻 002 的「不做持久化队列」
- [ ] `002/tasks.md` 末尾加一行指向 004
- [ ] 提交后推送

## 明确不做（本变更内）

Langfuse/OpenViking 的服务端备份（003 的事）、S3 sink、在线查询 WAL、多副本协商。
