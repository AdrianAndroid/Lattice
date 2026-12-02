# 任务：覆盖安装验证

按顺序执行。**当前全部未开始。**

## 1. 起环境

- [ ] 在台式机另起 `new-api-ab` 容器（官方 `v1.0.0-rc.52`），绑 `127.0.0.1:3000`，独立卷
- [ ] 首次初始化：建库、建渠道（指向云端网关）、建本地令牌
- [ ] 记录基线：`docker exec new-api-ab sh -c 'sqlite3 /data/one-api.db ".schema"' | shasum -a 256`
- [ ] 确认与 `newapi-dev`（`53000`）同时运行不冲突

**验证**：`curl -s localhost:3000/api/status` 返回 200。

## 2. 上游改造

- [ ] 云端新建专用令牌 `lattice-test`（不复用 `claude-code`）
- [ ] 本机新增一条 OpenAI 兼容渠道，Base URL = `https://newapi.zhaojian.xin`（不带 `/v1`）
- [ ] 模型列表与云端对齐（`ark-code-latest` 等），配置模型重定向
- [ ] 停用原 10 条直连渠道，**不删除**
- [ ] 关闭渠道自动测试，或把失败阈值放宽到 30s 以上

**验证**：`curl localhost:3000/v1/chat/completions` 用本机令牌能拿到真实模型回复。

## 3. 基线采集（A 组，原镜像）

- [ ] `scripts/golden/capture.sh`：发金标准 5 条请求，原始响应落盘
- [ ] `scripts/golden/normalize.py`：剔除 `id`/`created`/耗时/正文/向量，保留状态码、错误码、错误文案、模型名、`usage` 字段集合、分片数、首字延迟档位
- [ ] 输出 `baseline-A.json`

**验证**：同一组连跑两次，归一化结果自身 diff 为空（排除噪声干扰）。

## 4. 覆盖与对比（B 组）

- [ ] 构建带埋点的新镜像，tag 与 A 组区分（如 `new-api:lattice`）
- [ ] `docker stop` → 换镜像 → `docker start`，卷与 `run.env` 不动
- [ ] 复核 schema 哈希与 A 组一致
- [ ] 重跑采集，输出 `baseline-B.json`，与 A 逐字段 diff

**验证**：diff 为空；流式分片数相同、首字延迟无数量级退化。

## 5. 收尾

- [ ] 结论写回 `001` 阶段 2 的验收记录，注明"本机 A/B 已过，C 组由 002 契约 + 001 压测覆盖"
- [ ] 记录已知边界：无备份，回滚 = 删卷重建
- [ ] 提交并 push

## 明确不做

备份、C 组对照、性能压测、跨版本升级验证。见到这四类内容进入 006，说明范围失控。
