# 008 任务清单

## 后端

- [x] `pkg/latticetrace/latticetrace.go` 重写：`Config` + `atomic.Pointer[sender]` 快照，`Reload()` 平滑换队列（旧队列排空后退出，不关 channel、不丢在途 span）
- [x] 配置来源：`common.OptionMap` 优先，`LATTICE_TRACE_*` 兜底；键名 `LatticeTrace.{Enabled,Endpoint,QueueSize,TimeoutMs,ServiceName,AuthUser,AuthPass,AuthToken}`
- [x] 运行时状态：发送/失败/丢弃计数、队列水位、最近成功/错误时间、固定边界直方图算 p50/p95
- [x] `controller/lattice_trace.go`：GET/PUT config、GET status、POST probe，全部 `RootAuth`
- [x] `router/api-router.go` 注册 `/api/lattice/trace/*`
- [x] `main.go` 在 `model.InitOptionMap()` 后调用 `latticetrace.Reload()`，让启动时读到库里配置

## 前端

- [x] `features/system-settings/integrations/lattice-trace-section.tsx`：表单 + 状态卡 + 测试连接 + 5 秒轮询
- [x] 注册到 Operations 分区（`operations/section-registry.tsx`）
- [x] 前端重新构建，`web/dist` 换成现版 UI（`index.55a77b8092.js`）

## 部署

- [x] 二进制重编（`v1.0.0-rc.52-lattice`，138MB）
- [x] ECS 备份 `new-api.bak-20261203-093339` → 替换 → `docker restart`
- [x] `/api/status` 200，首页 bundle 已换新

## 验证

- [x] 登录链路 `login 200 → refresh 200 → config 200`
- [x] 热开关（关→开，无重启）
- [x] 探活 200 / 12ms
- [x] 真实 chat 200，`sent` 递增、`failed=0`
- [x] shuttle `received 792 / forwarded_ok 1112 / dropped 0 / failed 0`
- [x] A/B 压测（300×2，404 快速路径）：关 p50 9.82ms / 开 p50 9.59ms

## 遗留

- [ ] shuttle ingest 端鉴权（字段已预留，未启用）
- [ ] 模型排除配置（需求 2，已搁置）
- [ ] 配置变更留痕（本轮未做，仅在 option 表留下最终值）
