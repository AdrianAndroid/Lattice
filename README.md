# Lattice

个人自建 AI 基础设施的承重结构。网关、观测、记忆各是一个节点，通过 git submodule 引入各自的 fork，共用同一套连接规则。

名字取"格构"之意：不是几个组件挂在同一个架子上，而是**任意数量的节点按同一套杆件规则连成一张可生长的网**。以后加 prompt 管理、eval、缓存、审计、配额分析，都只是多一个节点——受力规则不变，名字不用改，结构不用重构。

## 当前节点

| 节点 | 角色 | 来源 | 锁定 |
|---|---|---|---|
| `vendor/new-api` | LLM 网关，对外统一模型名 `ark-code-latest` | fork `AdrianAndroid/new-api`（上游 QuantumNous/new-api） | `v1.0.0-rc.52` · 分支 `custom` |
| `vendor/langfuse` | trace 存储与检索，回答"这一次调用发生了什么" | fork `AdrianAndroid/langfuse`（上游 langfuse/langfuse） | `v3.227.1` · 分支 `custom` |
| `vendor/openviking` | 记忆与知识沉淀，回答"我们之前聊过什么" | fork `AdrianAndroid/OpenViking`（上游 volcengine/openviking） | `1e21e53` · 分支 `custom` |
| `collector` | **本仓库自研**，OTLP 收口 + 双路分发 | 本仓库 |

`collector` 不是 OTel Collector 的替代品。它只做一件现成组件做不了的事：把 trace 语义翻译成记忆语义。

## 数据流

```
客户端 (Claude Code / 任意 OpenAI 兼容 SDK)
        │
        │ 同步请求，网关视角
        ▼
   new-api ─────────────────────────▶ 上游渠道 (火山 / DeepSeek / SiliconFlow ...)
        │
        │ 异步旁路 (OTLP/HTTP)：永不阻塞、永不抛错、满了就丢
        ▼
   collector ──▶ Langfuse   trace：可查询、可分析、可对比渠道
             └─▶ OpenViking 记忆：会话消息 + 抽取
```

关键点：**采集是旁路，不是链路**。网关不知道 collector 是否存在，也不等它。

## 铁律

1. 请求协程只做一次非阻塞入队，序列化与网络发送全在后台。
2. 队列有界，满则丢弃并计数，绝不反压到请求路径。
3. 发送用独立 context + 短超时，绝不继承请求生命周期。
4. 探测失败不等于任务失败。服务会关机，跳过即可。
5. 未配置采集端点时整体 no-op，网关行为与没有 Lattice 时完全一致。

## 文档

| 文件 | 内容 |
|---|---|
| [docs/architecture.md](docs/architecture.md) | 架构全貌、非阻塞机制、探活模型、降级矩阵 |
| [docs/deployment.md](docs/deployment.md) | 拓扑、端口、域名、隧道、版本要求 |
| [docs/roadmap.md](docs/roadmap.md) | 分阶段实施与验收标准 |
| [docs/backup.md](docs/backup.md) | 备份与恢复：装什么、怎么恢复、边界在哪 |
| [docs/decisions/](docs/decisions/) | 架构决策记录（ADR） |
| [openspec/](openspec/) | 需求与规格，先写变更再实施 |

## 目录

```
lattice/
├── vendor/       # submodule 挂载点，全部指向自己的 fork
├── collector/    # 自研收口服务
├── deploy/       # compose / 反代 / 隧道配置
├── docs/         # 架构与决策文档
├── openspec/     # 需求与规格
└── scripts/      # 一次性运维脚本
```

## 引入与升级

克隆后必须初始化子模块，否则 `vendor/` 是空的：

```bash
git clone --recurse-submodules git@github.com:AdrianAndroid/Lattice.git
# 已克隆过：
git submodule update --init --recursive
```

升级上游是显式动作，不允许自动跟进：

```bash
cd vendor/new-api
git fetch upstream --tags
git rebase upstream/v1.0.0-rc.xx     # rebase，不 merge，保持补丁在顶部
git push origin lattice
```

规则：**只有 `new-api` 承载本地补丁**；另两个理论上保持零改动，submodule 只用来锁版本。第三方仓库一律用 tag 锁，禁止跟随默认分支。

## 状态

骨架与文档已就绪，实施未开始。第一个变更：`openspec/changes/001-observability-spine/`。
