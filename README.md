# Lattice

个人自建 AI 基础设施的承重结构。网关、观测、记忆各是一个节点，通过 git submodule 引入各自的 fork，共用同一套连接规则。

名字取"格构"之意：不是几个组件挂在同一个架子上，而是任意数量的节点按同一套杆件规则连成一张可生长的网。以后加 prompt 管理、eval、缓存、审计、配额分析，都只是多一个节点——受力规则不变，名字不用改，结构不用重构。

## 当前节点

| 组件 | 角色 | 来源 |
|---|---|---|
| `vendor/new-api` | LLM 网关，对外暴露统一模型名 `ark-code-latest` | fork of QuantumNous/new-api |
| `vendor/langfuse` | trace 存储与检索，回答"这一次调用发生了什么" | fork of langfuse/langfuse |
| `vendor/openviking` | 记忆与知识沉淀，回答"我们之前聊过什么" | fork of AdrianAndroid/OpenViking |
| `collector` | **本仓库自研**。OTLP 收口 + 双路分发 | 本仓库 |

`collector` 不是 OTel Collector 的替代品，它只做一件现成组件做不了的事：把 trace 语义翻译成记忆语义。

## 数据流

```
客户端 (Claude Code / API)
        │
        │ 同步请求
        ▼
   new-api ────────────────────────▶ 上游渠道 (火山 / DeepSeek / SiliconFlow ...)
        │
        │ 异步旁路 (OTLP/HTTP)，永不阻塞、永不抛错、满了就丢
        ▼
   collector  ──▶ Langfuse   (trace：可查询、可分析)
              └─▶ OpenViking (记忆：会话消息 + 抽取)
```

## 铁律

采集是旁路，不是链路。以下约束不接受任何"临时简化"：

1. **请求协程只做一次非阻塞入队**，序列化与网络发送全在后台 worker。
2. **队列有界，满则丢弃并计数**，绝不反压到请求路径。
3. **发送绝不继承请求 context**，用独立 context + 短超时。
4. **探测失败不等于任务失败**。服务可能关机、可能没开机，跳过即可。
5. **未配置采集端点时整体 no-op**，网关行为与没有 Lattice 时完全一致。

## 部署拓扑

| 位置 | 承载 |
|---|---|
| 阿里云 ECS | new-api（现有 `newapi.zhaojian.xin`）、frps、openresty 反代 |
| 本地台式机 `192.168.2.2` | collector、Langfuse、OpenViking |
| 链路 | 台式机 frpc → ECS frps → openresty → 域名 |

对外域名规划：`newapi.` → 网关，`langfuse.` → 观测，`openviking.` → 记忆。
`trace.` 只走隧道内网，**不公网暴露**——trace 里是明文 prompt。

探活方向：由 new-api 主动探 collector，而不是让服务上报心跳。挂掉的进程发不出心跳。

## 目录

```
lattice/
├── vendor/        # submodule 挂载点，全部指向自己的 fork
├── collector/     # 自研收口服务
├── deploy/        # compose / 反代 / 隧道配置
├── openspec/      # 需求与规格，先写变更再实施
├── scripts/       # 一次性运维脚本
└── docs/          # 架构决策记录
```

## 当前状态

骨架已建，尚未接入任何节点。第一条变更 `001-observability-spine` 已在 openspec 里定义完整规格——采集、分发、探活三项能力，实施尚未开始。
