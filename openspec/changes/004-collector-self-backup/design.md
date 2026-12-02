# 设计：collector 自带备份

原理见 `docs/architecture.md`、`003/design.md`。本文只写落地形态。**计划稿，未写代码。**

## 1. 先承认对 002 的推翻

002 `proposal.md` 第 27 行：「不做持久化队列。丢数据是设计内的。」
002 `design.md` 第 7 行：「单二进制、无状态、零本地文件。」

004 推翻这两条，只推翻**存储**这一层，不动「不反压上游」这条契约：

| 002 的取舍 | 004 之后 |
|---|---|
| 队列在内存，进程退出即丢 | 队列在 WAL，进程崩溃可回放 |
| 零本地文件 | 有 WAL 目录，有容量上限，可被驱逐 |
| 丢数据是设计内的 | 丢数据仍是**允许**的，但必须是**有记录、可审计**的丢 |

这条差别很关键：002 的「丢」是无声的，004 的「丢」在 `/metrics` 和备份包里都有账。

## 2. 状态模型

```
$LATTICE_DATA/
├── wal/
│   ├── 000001.seg          已 seal，只读，可被备份/可被回收
│   ├── 000002.seg
│   └── 000003.seg          active，唯一可写段
├── dead/
│   └── 2026-12-02/
│       └── dlq-000017.bin  死信，永不自动删
└── meta.json               计数快照、配置指纹、版本、last_seq
```

记录格式（定长头 + 变长体，逐条自校验）：

```
[len u32][crc32c u32][seq u64][payload ...]
```

- `len` 与实际读到的字节不符，或 crc 对不上 → 视为断口，**回放截断于此**，其后全部丢弃。这是崩溃一致性唯一的依据，不需要 fsync 每条。
- `seq` 单调递增，用于去重与「备份包覆盖到哪一条」的表达。

**段生命周期**：`active` ──(size ≥ 16 MiB 或 age ≥ 10 min)──▶ `sealed` ──(全部 ack)──▶ 可删。
删除条件只有一个：`segment.max_seq < min_unacked_seq`。不满足就留着，宁可占盘。

**死信**：一条批次重试 3 次仍失败，或入队超过 24h 未成功 → 移入 `dead/`。死信是「明知失败但还留着证据」的东西，**永不自动删**，只有人工 `collector dlq purge` 才清。

## 3. 200 与落盘的取舍

这是本变更唯一真正的性能风险点。三个模式：

| `LATTICE_WAL_MODE` | 行为 | 崩溃最多丢 | 附加延迟 |
|---|---|---|---|
| `off` | 纯内存，等价于 002 | 全部 | 0 |
| `segment`（默认） | 写页缓存，切段时 fsync | 一个段（≤16 MiB） | ~0 |
| `always` | 每条 fsync | 0 | 0.5–2 ms |

默认选 `segment`：span 是观测数据，丢 16 MiB 可接受，换来的是接收路径上零 syscall 阻塞。要对齐「接收 P99 < 5ms」这条既有契约，`always` 模式必须能一键关掉（配置项，不是编译期开关）。

`meta.json` 的 `min_unacked_seq` 每次 ack 后**延迟 1s 合并写**，不逐条落盘——它只是回收判据，落后 1 秒最多多留一个段。

## 4. 冻结协议（备份的核心）

外部脚本对正在写的 WAL 打包必然撕裂，这是「必须做在服务里」的唯一正当理由。协议只有四步：

```
1. freeze   ：持写锁把 active 指针切到新段，老段标记 sealed
              锁内只做「指针 + rename」，微秒级，接收路径只可能被推迟一次
2. collect  ：列已 sealed 段 + dead/ + meta.json，得到稳定的文件集合
3. pack     ：tar | age > out.tmp → fsync → rename 成最终名（原子可见）
4. publish  ：交给 sink；成功后按 keep 清理已发布的旧包
```

一致性论证：第 1 步之后，被收集的每个文件都不会再被写入（sealed 段只读、active 已换新），因此第 2 步列出的集合就是**某一个瞬间的切面**。回放按 `seq` 单调，段间无空洞，因为 `min_unacked_seq` 保证了被删段一定是已 ack 的。

`freeze` 期间不阻塞转发 worker：worker 继续消费 sealed 段里的记录，只是新写入去新段。备份与转发争的只有磁盘 IO。

## 5. 产物格式（与 003 对齐）

```
<SINK>/<SITE>/<YYYY-MM-DD_HHMM>/
├── collector-wal.tar.age
├── collector-dead.tar.age
└── manifest.json
```

`manifest.json` 在 003 的字段基础上加：

```json
{
  "component": "collector",
  "profile": "state",
  "wal": {"segments": 7, "first_seq": 1201, "last_seq": 88342, "max_seq_acked": 88190},
  "dead_letters": 42,
  "config_fingerprint": "sha256:...",
  "version": "0.1.0",
  "files": [{"name": "...", "bytes": 0, "sha256": "..."}]
}
```

`config_fingerprint` 是配置结构体的哈希（**不含密钥值**，只含键名与开关状态）。作用是恢复时能判断「这份状态是在什么配置下产生的」，而不是把 key 写进包。

对齐 003 不是为了美观：恢复时要能用同一套工具解包、校验 sha256、读 manifest。格式分叉一次，以后就得维护两个恢复器。

## 6. Sink 抽象

```go
type Sink interface {
    Put(ctx context.Context, name string, files []File, manifest Manifest) error
}
```

第一版只实现两个：

- `local`：写到 `$LATTICE_BACKUP_DIR`，默认路径，零依赖。
- `git`：与 003 相同的提交推送逻辑，**同一个仓库、不同前缀**（`collector/<site>/<time>/`）。省一个私有仓库，也省一次 ssh key 配置。

`s3` 留接口不实现——等真跑出体积数据再决定，现在写等于猜。

Git 模式下体积可控的关键：collector 的状态包只有「未转发 + 死信」，正常情况下应该 < 10 MB；如果某天报出 200 MB，说明转发链路已经堵了很久，这个数字本身就是告警。

## 7. 失败语义（不能污染主链路）

| 场景 | 行为 |
|---|---|
| 备份 panic | `recover` + `backup_failed_total++`，进程不退 |
| 备份超时 | 5 min 硬超时，杀掉打包，临时文件删掉 |
| 推送失败 | 重试 3 次（1/5/15 min 退避），仍失败则留在本地 outbox 等下次 |
| 磁盘不足 | 打包容量的 1.2 倍预检，不足则跳过 + 告警，不写半包 |
| WAL 超上限 | 驱逐最旧 sealed 段，`wal_evicted_total++`，日志限速 |

`/health` 增三个字段：`last_backup_at`、`last_backup_bytes`、`backup_failed_total`。备份状态**不能**让 `/health` 转 503——备份失败不是服务不可用，混进去又回到 002 批判过的「局部故障放大成全局静默」。

## 8. 待定项（打磨需求时逐条拍板）

1. **`LATTICE_WAL_MODE` 默认值**。倾向 `segment`，但台式机是机械盘还是 SSD 没确认，机械盘上 16 MiB 段 fsync 可能到几十 ms。
2. **段大小 16 MiB**。太小导致段数多、备份碎；太大导致崩溃丢得多。512 MiB 内存的机器上 16 MiB 是安全值，但要按实际机器定。
3. **死信重投策略**。`dlq requeue` 是人工命令还是可以定时自动（比如 Langfuse 恢复后自动补发 24h 内的死信）？自动补发会带来重复，需要 trace_id 去重。
4. **备份频率与 003 的冲突**。003 的 timer 是 07:00，collector 的自备份若也定 07:00，两个任务会抢同一块盘和同一个远端。倾向错开到 07:30，并让 collector 备份走 `Nice=10`。
5. **是否合并进 002**。004 依赖 002 的代码，但语义上是独立能力。倾向独立变更 + 在 002 的 tasks 末尾加一句「WAL 与备份见 004」，不把两件事混成一个验收。
6. **WAL 总量上限**。默认 2 GiB？还是按磁盘剩余 20% 动态？前者可预期，后者自适应但行为不可复现。
7. **是否保留「无 WAL」模式做对照**。`off` 模式留着能证明 WAL 的代价，但也多一条要被测试覆盖的路径。倾向留着，因为它是回滚开关。
8. **恢复工具形态**。`collector restore` 子命令 vs 独立 `collector-restore` 二进制。前者省一个产物，后者能在一台没装 collector 的机器上解包。

## 9. 测试

| 用例 | 断言 |
|---|---|
| 崩溃恢复 | 写 1000 条后 `kill -9`，重启回放，转发 1000 条，`seq` 无缺 |
| 断口截断 | 手工把最后一个段截掉 3 字节，回放不报错，只丢最后一条 |
| 备份一致性 | 高并发写入时冻结，包内 `last_seq` 与 `max_seq_acked` 自洽，回放后无空洞 |
| 冻结不阻塞 | 触发备份的瞬间，接收 P99 仍 < 5ms |
| 死信保留 | Langfuse 挂 30 s，条目进死信，重启后仍在，备份包含之 |
| 磁盘满 | 用 loop 挂 10 MB 分区，写满后 `wal_evicted_total` 递增，进程存活 |
| 无明文 | `strings *.age` 不含 trace 内容、`sk-lf-`、`pk-lf-` |

覆盖率不是目标，这七条是真实契约。
