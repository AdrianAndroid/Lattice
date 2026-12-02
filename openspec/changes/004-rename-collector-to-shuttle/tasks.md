# 任务：collector 更名为 shuttle

**当前全部未开始。** 每一步都能独立验证。

## 1. 目录与文件

- [x] `collector/` → `shuttle/`（`git mv`，保留 `.gitkeep`）
- [x] `openspec/changes/002-collector-bootstrap/` → `002-shuttle-bootstrap/`
- [x] `specs/collector-ingest/` → `specs/shuttle-ingest/`
- [x] `specs/collector-routing/` → `specs/shuttle-routing/`
- [x] `docs/decisions/003-self-built-collector.md` → `003-self-built-shuttle.md`

**验证**：`git status` 显示为 rename 而非 delete + add。

## 2. 文本替换

- [x] `README.md`：节点表、数据流图、目录树
- [x] `docs/architecture.md`：拓扑图、探活段、降级矩阵
- [x] `docs/deployment.md`：端口表、拓扑图、健康检查
- [x] `docs/roadmap.md`：阶段标题与验收项
- [x] `docs/decisions/003`、`004`、`005` 正文与 ADR 标题
- [x] `openspec/project.md`
- [x] `openspec/changes/001-*`、`002-*` 的 proposal / design / tasks / specs

**验证**：替换后通读一遍，确认「OTel Collector」「官方 collector + 自研翻译器」等对上游的指称没有被误改。

## 3. 校验与提交

- [x] `grep -ri collector .`（排除 `vendor/`）只剩上游指称
- [x] 检查 markdown 相对链接：ADR 文件名、变更目录名是否还有旧引用
- [x] 提交并 push
