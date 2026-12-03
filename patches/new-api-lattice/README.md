# new-api 侧补丁（Lattice）

上游仓库：`github.com/QuantumNous/new-api`
基线提交：`04dfcbb7128982d78b63a2ecb15f6d20c7305f44`（tag `v1.0.0-rc.52` 之后一个 docs commit）
当前线上产物：`v1.0.0-rc.52-lattice`，部署在阿里云 ECS `/opt/new-api-lattice/bin/new-api`。

## 补丁内容

`lattice-trace.patch` 一次性包含三项改动：

1. **埋点**（`pkg/latticetrace/`、`controller/relay.go`）：真实转发结束后组装 OTLP span 送 shuttle，全异步、队列满即丢。
2. **热加载配置 + 运行时状态**（`pkg/latticetrace/latticetrace.go`）：配置存 `option` 表，`atomic.Pointer` 快照热切换，队列/超时可在线改。
3. **配置界面**（`controller/lattice_trace.go`、`router/api-router.go`、`main.go`、`web/src/features/system-settings/...`）：系统设置 → Operations → 「Lattice 追踪」，含表单、状态卡、测试连接。

## 打补丁

```bash
git clone git@github.com:QuantumNous/new-api.git
cd new-api
git checkout 04dfcbb7128982d78b63a2ecb15f6d20c7305f44

# 1) 应用补丁
git apply --3way /path/to/patches/new-api-lattice/lattice-trace.patch

# 2) 版本号（二进制会把 VERSION 注入 /api/status）
echo "v1.0.0-rc.52-lattice" > VERSION

# 3) 前端（Node 20+）
cd web && bun install && ./node_modules/.bin/rsbuild build --distPath ./dist-new \
  && rm -rf dist && cp -r dist-new dist && cd ..

# 4) 二进制（Go 1.26.10；容器内编译避免本机工具链问题）
docker run --rm -v "$PWD:/build" -w /build \
  -v sandbox_go-mod-cache:/go/pkg/mod -v sandbox_go-build-cache:/root/.cache/go-build \
  -e GOTOOLCHAIN=auto -e GOFLAGS=-mod=mod -e CGO_ENABLED=0 \
  golang:1.26-bookworm \
  go build -buildvcs=false -trimpath \
  -ldflags "-s -w -X github.com/QuantumNous/new-api/common.Version=$(cat VERSION)" \
  -o /build/new-api-lattice .
```

注意两点，都是踩过的坑：

- `go.mod` 要求 go ≥ 1.26.10，而 `golang:1.26-bookworm` 镜像自带 1.26.5，必须 `GOTOOLCHAIN=auto`。
- 目录是 bind mount，`-buildvcs=false` 必需，否则 git 归属报错。

## 升级到新版上游

按顺序 `git apply --3way` 该补丁；冲突集中在：

- `controller/relay.go`：`Relay()` 末尾的 defer，一般只冲突上下文。
- `router/api-router.go`：`/lattice/trace` 路由组，插在 `optionRoute` 之前。
- `main.go`：`model.InitOptionMap()` 之后一行 `latticetrace.Reload()`。
- `web/src/features/system-settings/operations/section-registry.tsx`：数组末尾一个 section 条目。

## 回滚

ECS 上保留了替换前的二进制：`/opt/new-api-lattice/bin/new-api.bak-*`。回滚即换回文件并 `docker restart new-api`；配置项留在 `option` 表不会被删除，旧二进制不认识这些键，等同 no-op。
