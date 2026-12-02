# 设计：shuttle 骨架

原理与取舍见 `docs/architecture.md`。本文只写落地形态。**这是计划稿，未写一行代码。**

## 1. 进程形态

单二进制、无状态、零本地文件。启动只读环境变量，退出不留痕迹。**两条 listener，端口不共用。**

```
ingest :8099                        ui :8098
├─ POST /v1/traces                  ├─ GET /health
│    解包校验（同步，只为判 400/200）  ├─ GET /metrics
│    入队（非阻塞，满了丢）            └─ GET /api/snapshot   ← 005 填内容
▼
有界队列(2048) ──▶ 2 worker ──▶ Langfuse OTLP
```

**为什么要分开**：`/v1/traces` 无鉴权，是给 new-api 直连的；UI 与 `/metrics` 要给人看，将来可能挂反代。共用一个端口意味着“为了打开面板做的任何反代或 `0.0.0.0` 绑定”，都会顺带把无鉴权写入口拖到公网（`deployment.md` §8.1）。002 只拆端口、不填页面，页面留给 005。

关键点：**接收与转发之间必须有一道队列**。没有队列就只能是"收到即转发"，Langfuse 慢 2 秒，发送方的 `POST` 就挂 2 秒——这等于把旁路的故障重新拉回上游。这是 002 唯一不能省的结构。

## 2. 目录

```
shuttle/
├── go.mod                          module github.com/adrianandroid/lattice/shuttle
├── cmd/shuttle/main.go           组装：config → server → 优雅关闭
├── internal/config/config.go       环境变量 → 结构体，缺省值集中
├── internal/ingest/handler.go      POST /v1/traces
├── internal/ingest/decode.go       protobuf / JSON 双解码 + 基本校验
├── internal/route/router.go        双路分发；阶段 1 只注册 Langfuse 一路
├── internal/export/langfuse.go     OTLP → Langfuse，含鉴权头与超时
├── internal/health/state.go        下游状态（unknown/alive/dead）
├── internal/metrics/counters.go    六个计数器，atomic
└── internal/server/server.go       路由注册 + SIGTERM 处理
```

不建 `pkg/`。没有外部使用者的东西不进公共目录。

## 3. 配置

| 环境变量 | 缺省 | 说明 |
|---|---|---|
| `LATTICE_LISTEN` | `:8099` | 采集监听地址 |
| `LATTICE_UI_LISTEN` | `:8098` | 面板与 `/metrics` 监听地址 |
| `LANGFUSE_OTLP_URL` | 空 | 为空则该路不注册，只收不发（便于先验证接收） |
| `LANGFUSE_PUBLIC_KEY` | 空 | Basic Auth 用户名 |
| `LANGFUSE_SECRET_KEY` | 空 | Basic Auth 密码 |
| `LATTICE_UPSTREAM_TIMEOUT` | `2s` | 单次导出超时 |
| `LATTICE_QUEUE_SIZE` | `2048` | 有界队列容量，与 SDK 默认一致 |
| `LATTICE_WORKERS` | `2` | worker 数 |
| `LATTICE_SHUTDOWN_GRACE` | `5s` | SIGTERM 后冲刷上限 |

所有缺省值只允许出现在 `config.go` 一处。别处出现硬编码即视为缺陷。

## 4. 接收语义

| 条件 | 响应 | 理由 |
|---|---|---|
| 方法不是 POST | 405 | |
| `Content-Type` 非 protobuf/JSON | 415 | 不透传猜格式 |
| 解包失败 | 400 | 这是调用方的错，可以告知 |
| 解包成功 | **立即 200** | 之后的事与调用方无关 |
| 队列满 | 200 + `dropped++` | 丢弃不反压，这是与发送方的契约 |

**为什么解包失败返 400 而队列满仍返 200**：400 表示"你发的东西我读不懂"，调用方能修；队列满表示"我这会儿忙"，但催调用方重发只会让情况更糟，而且发送方本来就该丢掉。两种失败的正确回应方向相反。

## 5. 转发契约

```
POST {LANGFUSE_OTLP_URL}
Authorization: Basic base64("<public_key>:<secret_key>")
Content-Type: application/x-protobuf          ← 与原请求一致，原样透传
x-langfuse-ingestion-version: 4
```

- **原样透传原始字节**，不重新序列化。重新序列化会丢未知字段，也会让 JSON 输入退化。
- 超时 `2s`，**不重试**（计划阶段先不重试，见 §8 待定项 6）。失败即 `failed++`。
- 失败日志限速：每 30 秒最多一条，附带累计失败数。关机时段每秒几百条日志会把磁盘写满，而这类日志没有信息增量。

## 6. Health

```json
{
  "status": "ok",
  "shutdown": false,
  "downstream": {"langfuse": "unknown"},
  "counters": {"received": 0, "decoded_failed": 0, "forwarded_ok": 0, "forwarded_failed": 0, "dropped": 0, "queue_depth": 0}
}
```

- **恒 200**，即使下游全挂。下游挂不是 shuttle 挂，混为一谈会让上游把局部故障放大成全局静默（`architecture.md` §6）。
- 关闭中返回 503，让上游停止投递。
- `downstream` 状态来自最近 N 次导出的成败，不额外发探测请求——shuttle 不需要主动探 Langfuse，它的导出本身就是探测。

## 7. 优雅关闭

```
SIGTERM
 ├─ 立即：shutdown=true，/health 转 503
 ├─ 关闭 listener（不再接新请求）
 ├─ 关闭队列入口，worker 冲完剩余批次
 └─ 超过 5s：丢弃剩余，记录 dropped，退出 0
```

退出码：正常 0；配置非法 1。不因下游不可达而返回非 0——那会让编排系统误以为要重启。

## 8. 待定项（打磨需求时逐条拍板）

1. ~~**模块路径**~~ **已定（2026-12-02）：独立 module**，`github.com/adrianandroid/lattice/shuttle`。shuttle 不依赖 Lattice 其他代码，独立 module 让 `go mod tidy` 互不干扰。Go 版本 `go 1.26` + `toolchain go1.27.1`，前者对齐 new-api，后者锁住本机构建。
2. **`/metrics` 是否引 Prometheus client**。手写六个计数器输出约 40 行；引 client_golang 多一个依赖树。倾向手写——只有六个数字，格式稳定。
3. ~~**队列容量 1024 还是 2048**~~ **已定（2026-12-02）：2048，2 个 worker**。与 OTel SDK 默认一致，ADR-002 已同步修订，两处口径的矛盾消失。
4. **是否收 OTLP JSON**。new-api 走 proto，JSON 只为手工 `curl` 调试方便。可以只做 proto + 一个 `scripts/send-span.sh` 走 proto，省一条代码路径。
5. **Langfuse 鉴权用哪套 key**。`pk-lf-*`/`sk-lf-*` 来自项目设置；`deployment.md` 提到 `openviking.zhaojian.xin` 的 basic auth 是另一套，别混。
6. **失败要不要重试**。重试的价值在于应对瞬时抖动，但下游是每天关机 6 小时的台式机，"抖动"其实是常态。倾向不重试、只计数，把重试留给阶段 3 的批量记忆写入。
7. **明文 prompt 的保留期**。属于 Langfuse 侧配置，但决定 ClickHouse 磁盘增速。这条越早定越好，否则跑两周就得清库。
8. **阶段 1 是否先留 OpenViking 空路由**。留空壳能让 `router` 接口一次成型，阶段 3 只填实现；不留则阶段 3 要改接口。倾向留：一个 nil exporter 的成本几乎为零。

## 9. 测试

| 用例 | 断言 |
|---|---|
| 头部契约 | mock Langfuse 收到的 `Authorization` / `x-langfuse-ingestion-version` / `Content-Type` 逐字正确 |
| 解码 | proto 与 JSON 各一份样本都能解析；坏字节返 400 |
| 不阻塞 | mock 上游 hang 10s，并发 1000 次 `POST`，p99 < 5ms |
| 满即丢 | 队列置 4、worker 置 1、上游 hang，`dropped` 递增且响应仍 200 |
| 下游挂 | mock 返 500，`forwarded_failed` 递增，进程不退出、`/health` 仍 200 |
| 优雅关闭 | SIGTERM 后在途批次完成，`/health` 已 503，退出码 0 |
| 透传保真 | 1 MiB protobuf body，上游收到的字节与发送逐字节一致 |

不追求覆盖率，只保这七条真实契约。
