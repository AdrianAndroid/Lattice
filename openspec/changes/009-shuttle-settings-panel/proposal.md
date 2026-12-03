# 009 · shuttle 设置页（运行期策略）— 指路

- 状态：已实施并部署到台式机，待实机验收
- 日期：2026-12-03
- 代码变更：**在 `shuttle` 仓库**，见 `openspec/changes/009-shuttle-settings-panel/`（proposal + tasks）与提交 `9560c75`、`5434fca`。

## 一句话

面板右上角「⚙ 设置」提供 OpenViking / Langfuse 两个独立面板：地址、密钥、写入模式、排除规则。配置落 `data/settings.json`（0600，明文密钥，不入库），保存即原子热生效，不用重启容器；写接口要求独立的 `X-Write-Token`。

## 为什么变更建在 shuttle

代码全在 shuttle（`internal/settings`、两个 exporter、`internal/dashboard`）。lattice 侧只保留本指路条目，避免同一个变更两处维护、两套编号。

## 与 008 的关系

008 是「new-api 里配置连哪个 shuttle」；009 是「shuttle 里配置连哪个下游、怎么过滤」。前者决定数据往哪台机器送，后者决定到了之后怎么分发。

## 关键决定（用户已确认）

| 决定 | 取值 |
| --- | --- |
| 面板形态 | 两个独立面板（OpenViking / Langfuse） |
| 排除规则 | `embed`/`embedding` 锁定不可删，可追加 |
| URL | 每路可自定义并持久化，当前有默认值 |
| 密钥 | 也进面板（明文存储，页面掩码） |
| 写接口暴露 | 公网可写 + 独立写令牌 |
| 错地址处理 | 不回滚，只告警 |

## 验收入口

- 面板：`https://shuttle.zhaojian.xin/settings.html`（查看口令见凭据归档）
- 取写令牌：台式机上 `docker exec lattice-shuttle shuttle token`
- 生效配置：`curl -s localhost:8098/api/settings`
