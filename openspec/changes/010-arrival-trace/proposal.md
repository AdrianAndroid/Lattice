# 010 · shuttle 面板到达流水（指路条目）

- 状态：已上线（2026-12-03）
- 实施仓库：`shuttle`（本仓库只留指路条目，不改代码）

## 一句话

shuttle 面板补上「到达侧」观测：按消息追加的 1000 条定长 FIFO，画出「消息大小」柱子与「到达间隔」折线，解决「队列深度恒为 0，看起来什么都没发生」的问题。

## 去哪看

- 变更全文：shuttle 仓库 `openspec/changes/archive/2026-12-03-010-arrival-trace/`
- 部署记录：本仓库 `docs/deployment.md` 第 16 节
- 线上：`https://shuttle.zhaojian.xin`（面板下方两张卡）

## 不做什么（沿用）

不统计 span 条数（要解 OTLP，碰热路径）、不做时间窗切换、不落盘。理由见 shuttle 侧 proposal。
