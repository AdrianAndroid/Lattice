# 设计：collector 里的备份开关

**只做遥控器。** 备份的全部语义仍然由 `scripts/backup/lattice-backup.sh` 承担。

## 1. 边界画在哪

```
浏览器 ──POST /admin/backup──▶ collector ──exec──▶ lattice-backup.sh
                                  │                    │
                                  └─ 只记退出码和日志尾  └─ 导出/加密/推送/保留（003 的事）
```

collector 不知道备份包长什么样、放哪里、加没加密。它只需要知道一件事：**子进程退出码是几**。这条边界一旦模糊（比如 Go 里开始拼 `pg_dump` 参数），003 的文档就立刻变成两份真相。

## 2. 端点

| 方法 | 路径 | 行为 |
|---|---|---|
| `GET` | `/admin/backup` | 返回一个 HTML 页面：一个大按钮 + 状态区，2s 轮询状态 |
| `POST` | `/admin/backup` | 起子进程，立即 `202 {run_id}`；已有运行中 → `409` |
| `GET` | `/admin/backup/status` | `{run_id,state,started_at,finished_at,exit_code,tail}` |

`state` 只有四个值：`running` / `success` / `failed` / `never`。退出码 0 才是 `success`，其余一律 `failed`——脚本自己的退出码语义（1 配置、2 导出、3 锁、4 推送）原样透出，不在 Go 里翻译，否则两处定义会漂。

## 3. 运行模型

```go
type Runner struct {
    mu      sync.Mutex     // 单飞
    cur     *Run           // 最近一次（只留一个）
    script  string
    timeout time.Duration
}
```

- **单飞**：`TryLock` 失败即 `409`。不排队——备份是重 IO 操作，排队只会让用户以为点了没反应，然后点十次。
- **超时**：`exec.CommandContext` + `LATTICE_BACKUP_TIMEOUT`（默认 15m）。上下文取消后向**进程组**发 `SIGKILL`（`Setpgid: true`），否则脚本里的 `git push` 会变孤儿继续跑。
- **输出**：`stdout/stderr` 合并进一个 64 KiB 环形缓冲，只留尾部。备份脚本的日志能到几 MB，全留没意义，而排错只需要最后几十行。
- **环境**：子进程继承 collector 的环境，额外注入 `LATTICE_BACKUP_CONF`（若配置了）。不 `cd`，脚本自己算路径。
- **不重试**。失败就是失败，用户看得见，再点一次比自动重试更可控。

## 4. 鉴权与默认关闭

```
LATTICE_ADMIN_TOKEN 为空  → /admin/* 路由根本不注册（404）
LATTICE_ADMIN_TOKEN 非空  → 校验 Authorization: Bearer <token> 或 ?token=<token>
```

**默认关闭**是硬要求。这个端点能起子进程，等于半个 RCE 面；一个配置遗漏就把它暴露到 `:8099` 上，代价太大。宁可默认没有。

`?token=` 是为了让浏览器直接打开页面——HTML 页面无法自己加 header。代价是 token 会进 URL 和浏览器历史，所以文档里要写清：**只在内网或 frp 后面用，且 token 用一次性长随机串**。

`POST` 校验 `Origin` 与 `Host` 同源，挡掉跨站表单提交（否则任意网页都能让你的 collector 跑一次备份，虽然危害有限，但拒绝免费更好）。

## 5. 页面

一个文件，内联 CSS，无 JS 框架：

```html
<h1>备份</h1>
<button id="go">立即备份</button>
<pre id="out">未运行</pre>
```

点按钮 → `POST`（带 token）→ 轮询 `status` 到非 `running` → 渲染退出码和日志尾。失败时把 `tail` 直接显示出来，不折叠——这个页面唯一的用途就是"出问题时能立刻看到原因"。

## 6. 配置

| 环境变量 | 缺省 | 说明 |
|---|---|---|
| `LATTICE_ADMIN_TOKEN` | 空 | 空则不注册 `/admin/*` |
| `LATTICE_BACKUP_SCRIPT` | `scripts/backup/lattice-backup.sh` | 绝对路径优先；相对路径按进程 cwd 解析 |
| `LATTICE_BACKUP_CONF` | 空 | 透传给脚本的配置文件路径 |
| `LATTICE_BACKUP_TIMEOUT` | `15m` | 硬超时 |

四项都进 `config.go`，与 002 的约定一致：缺省值只允许出现在一处。

## 7. 部署前提

- collector 与脚本必须**同机**。跨机就是另一套东西（agent + 队列），不在本变更。
- 脚本需要 `age`/`openssl`、`curl`、`git`，collector 的 systemd 单元里 `PATH` 要包含它们——systemd 的默认 `PATH` 比登录 shell 窄，这是最容易踩的坑。
- 脚本文件权限：collector 的运行用户要能执行它，且能读 `backup.env`（600）。不要为了省事把权限放宽到 644。
- 与 003 的 timer 并存没有冲突：脚本自己有 `.lock`，同时跑第二次会以退出码 3 失败，按钮会如实显示「已有实例在跑」。

## 8. 待定项

1. **`GET /admin/backup` 是否需要登录页**。现在靠 `?token=`，够用但丑。要不要加个表单 POST 换 cookie？
2. **要不要显示当前备份包的体积**。脚本不返回这个信息，得去读 `manifest.json`，那就越界了。倾向不做。
3. **是否允许带参数**（如 `?plain=1` 跳过加密）。倾向永不开放——能跳过加密的按钮等于没有加密。
4. **状态是否需要跨重启保留**。现在只存内存，重启即 `never`。要不要落一个小 json？

## 9. 测试

| 用例 | 断言 |
|---|---|
| 正常触发 | POST 返 202，轮询到 `success`，`exit_code=0` |
| 重复触发 | 第二次 POST 返 409，第一次不受影响 |
| 无 token | 未配置时三个端点全 404；配置后错 token 返 401 |
| 跨站 | `Origin: https://evil.com` 的 POST 返 403 |
| 脚本缺失 | 返 503，body 含期望路径，进程存活 |
| 超时 | 用一个 `sleep 999` 的假脚本，`LATTICE_BACKUP_TIMEOUT=1s`，1s 后 `failed` 且进程组无残留 |
| 不干扰主链路 | 备份运行中并发 1000 次 `POST /v1/traces`，P99 不变 |
