# ADR-005：观测平台选 Langfuse

- 状态：已采纳
- 日期：2026-12-01

## 背景

需要自托管一个 LLM trace 平台：能看到每次调用的输入输出、token、耗时、成本，能按模型/渠道聚合对比，最好能直接被我改动。

候选四个：Langfuse、Arize Phoenix、Opik、MLflow。

## 对比

| | Langfuse | Phoenix | Opik | MLflow |
|---|---|---|---|---|
| 许可 | MIT（核心） | ELv2 | Apache-2.0 | Apache-2.0 |
| 后端语言 | TypeScript | Python | Java | Python |
| 存储 | Postgres + ClickHouse + Redis + MinIO | SQLite / Postgres | ClickHouse + MySQL/PG + Redis | Postgres / 文件 |
| 部署形态 | 多容器 | 单容器 | 多容器 | 单进程 |
| OTel | 原生 OTLP 摄入 | OTel 原生 | 支持 | 弱 |
| 改造难度 | 低（TS 单仓） | 中（Python） | 高（Java 后端） | 中 |

## 决策

选 Langfuse。

## 理由

**许可最干净。** MIT 核心意味着随便改、随便自用，不用考虑"提供服务"的边界。Phoenix 的 ELv2 在自用场景没问题，但一旦想对外提供或做二次分发就会撞墙，而这种限制往往在投入之后才被发现。

**技术栈重合。** TypeScript 单仓，与既有前端经验一致。改一个 Vue/React 页面或加一个 API 端点，不用跨语言。Opik 的 Java 后端直接排除——为了加一个自定义字段去动 Java 服务，投入产出比太差。

**OTLP 原生。** 它能直接作为 OTel 后端接收 span，不需要为它写专用 exporter。这一点让 collector 的分发逻辑变得对称：两个下游，一个 OTLP，一个自定义，各自的 exporter 独立。

## 代价

**栈重。** 四个有状态服务，台式机要同时跑 Postgres、ClickHouse、Redis、MinIO。这是选它的主要成本。

缓解：台式机是专用服务器，不是笔记本；且这套服务不要求高可用，可以给 ClickHouse 设较小的内存上限，MinIO 换成本地卷。

**版本要求。** OTLP 摄入从 v3.22.0 起提供，低于这个版本只能走已废弃的 ingestion API。部署时锁版本，不要用 latest。

## 被否掉的选项

- **Phoenix**：单容器、轻，是很好的起点，但许可限制和 Python 栈让它不适合作为长期可改的底座。如果哪天需要"五分钟看到一个 trace"，可以临时起一个做验证。
- **Opik**：功能全，但 Java 后端 + 组件最多，改造成本最高。
- **MLflow**：定位是实验管理，不是 LLM 调用观测。用它做 trace 要绕很多弯。
