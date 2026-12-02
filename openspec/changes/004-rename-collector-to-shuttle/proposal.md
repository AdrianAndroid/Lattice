# 变更 004：collector 更名为 shuttle

> 状态：**已实施**。纯结构性改名，不改任何运行时行为。

## 为什么

1. **`collector` 是上游的通用产品名。** OpenTelemetry Collector 占着这个词，而本项目恰好不替代它——README 与 ADR-003 各自写了一段"不是 OTel Collector"来澄清。名字越中性，这段澄清就得跟着文档一起长。
2. **名字没说出职责。** 它在数据流里的动作是穿梭：一条 OTLP 收进来，向 Langfuse 与 OpenViking 两侧投递。`shuttle` 是梭子，与 Lattice 的织造隐喻同源。
3. **时机是唯一的成本变量。** 目录里只有一个 `.gitkeep`，零行代码，容器名、镜像名、compose service、端口别名都还没固化。此刻改名只动文档；`002` 一旦开工，成本会扩散到部署配置与线上服务名。

## 改名映射

| 旧 | 新 |
|---|---|
| `collector/` | `shuttle/` |
| `openspec/changes/002-collector-bootstrap/` | `002-shuttle-bootstrap/` |
| `specs/collector-ingest/` | `specs/shuttle-ingest/` |
| `specs/collector-routing/` | `specs/shuttle-routing/` |
| `docs/decisions/003-self-built-collector.md` | `003-self-built-shuttle.md` |
| module `github.com/adrianandroid/lattice/collector` | `github.com/adrianandroid/lattice/shuttle` |

## 不做什么

- **不留 `collector` 别名或兼容层。** 没有代码、没有部署，没有需要兼容的对象。
- **不改对外契约。** 端口 8099、端点 `/v1/traces` 与 `/health`、环境变量前缀都与名字无关，改动只会无谓地扩大回归面。
- **不改对上游的指称。** "OTel Collector"、"官方 collector + 自研翻译器"这类表述指向的是别人的产品，保持原样。

## 验收

1. 全仓库（排除 `vendor/`）`grep -ri collector` 只剩对上游产品的指称。
2. 目录搬迁走 `git mv`，`git log --follow` 能追到改名前。
3. 文档里的交叉引用（ADR 文件名、变更目录名）全部可跳转，无死链。
