# 项目上下文

## 这是什么

Lattice 是个人自建的 AI 基础设施承重结构，服务一个目标：**每一次 LLM 调用都留得下痕迹，也攒得成记忆**。

节点通过 git submodule 引入，全部指向本人 fork，保证可改、可 rebase 上游：

- `vendor/new-api` — 已在生产运行的网关（`newapi.zhaojian.xin`）
- `vendor/langfuse` — trace 观测
- `vendor/openviking` — 记忆与上下文库（`openviking.zhaojian.xin`）

`collector` 是本仓库唯一的自研代码，把 OTLP trace 同时投给 Langfuse 与 OpenViking。

## 约束

### 硬约束

- **采集不影响网关**。旁路、异步、fail-open。网关在没有 Lattice 时的行为必须与部署后一致（除 trace 之外）。
- **不写本地状态文件**。进度、水位、健康状态一律来自服务端或内存。
- **密钥不入库**。`api_key`、`sk-*`、`pk-lf/sk-lf` 只通过环境变量注入。

### 环境事实

- 网关：阿里云 ECS 侧反代，版本 v1.0.0-rc.52，前置 openresty。
- 旁路组件：本地台式机 `192.168.2.2`，**每天 00:00 关机、次日 06:00 开机**，可能不定时关机。
- 因此：探测失败、投递失败、commit 失败都是**预期情况**，不告警、不重试轰炸、不改服务器配置。

### 协作约定

- 需求走 OpenSpec：先建 `openspec/changes/<id>/`，再动手。
- 改动提交后立即 push，不留在本地。
- 后端 Go，前端 Bun，与 new-api 保持一致，不引入第二套工具链。

## 已知边界

- new-api 的 `Log` 表不存 prompt/completion 正文，正文只能靠流量经过时截取。
- OpenViking 没有 OpenAI 兼容代理（`/v1/*` 404），客户端 base_url 不能指向它。
- Langfuse 的 OTLP 端点只收 HTTP/protobuf，**不支持 gRPC**；Go SDK 默认 gRPC，必须显式覆盖。
- Langfuse self-hosted 的 OTLP 摄入从 v3.22.0 起提供。
- OpenViking 的 `message_count` 在 commit 后归零，真实水位看 `total_message_count`。
