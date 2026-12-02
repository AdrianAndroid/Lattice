# new-api 埋点补丁（变更 007）

在 new-api 源码树里加两处东西，就能把每一次真实转发变成一条 OTLP span 送给 shuttle。

## 文件

- `pkg-latticetrace/latticetrace.go` → 复制到 new-api 的 `pkg/latticetrace/latticetrace.go`
- `controller-relay.go.patch` → 打到 new-api 的 `controller/relay.go`（基于 `v1.0.0-rc.52` 之后的分支，台式机 HEAD `7c28993`）

## 应用

```bash
cd /path/to/new-api
mkdir -p pkg/latticetrace
cp <本目录>/pkg-latticetrace/latticetrace.go pkg/latticetrace/
patch -p0 controller/relay.go < <本目录>/controller-relay.go.patch
```

编译时需要前端产物（`web/default/dist`、`web/classic/dist` 被 `go:embed`），且源码目录不是 git 仓库时要 `go build -buildvcs=false`。

## 运行

```bash
LATTICE_TRACE_ENDPOINT=http://<shuttle>:8099/v1/traces ./new-api
```

不设 `LATTICE_TRACE_ENDPOINT` 则整体 no-op，网关行为与未部署时完全一致。

可选变量：

| 变量 | 默认 | 说明 |
| --- | --- | --- |
| `LATTICE_TRACE_QUEUE` | 1024 | 内存队列长度，满了直接丢并计数 |
| `LATTICE_TRACE_TIMEOUT_MS` | 3000 | 单次投递超时 |
| `LATTICE_TRACE_SERVICE` | `new-api` | span 里的 `service.name` |

## 边界

- 只发元数据：模型、分组、token/user/channel id、是否流式、状态码、耗时、错误码、`X-Session-Id`。
- **不发 prompt，不发回答正文**。
- 队列满即丢，不反压、不重试轰炸；shuttle 挂了网关依旧正常返回（已实测）。
