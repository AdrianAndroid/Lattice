# 全栈健康审计（2026-12-05）

范围：台式机 192.168.2.2 上 33 个运行容器、20 条 frp 公网映射、云主机 8 个 nginx 站点。

## 一、已处置

| 项 | 动作 | 验证 |
| --- | --- | --- |
| swap 打满 | 新增 /data/swapfile2 8G，写入 /etc/fstab | Swap 9Gi，used 2.0Gi，free 8.0Gi |
| 残留重复 frpc | 删除已退出(1)的 1Panel-frpc-HxTy | 仅剩 frpc 在跑 |

## 二、公网暴露面（高危）

经 frp 直接暴露，未经反代、无额外认证：

- supabase-db tcp 54322：Postgres 原始端口，口令 32 位强，但不应公网可达
- vnc tcp 55900：x11vnc，仅 8 位 VNC 口令、明文协议
- filebrowser tcp 50071：挂载 /data 与 /Backup，可读写文件
- guacamole tcp 50322：远程桌面网关
- minio 控制台 59001 / S3 59000
- supabase-studio 54323、supabase-kong 54321
- tsdd 系列 50082/50083/58090/55300/55100/55200/59000
- openviking 50001、ssh 50122

## 三、稳定性

1. 无自动备份：deploy/systemd/lattice-backup.timer 未安装，~/.config/lattice/backup.env 不存在，备份从未执行。
2. 无 healthcheck：lf-web/lf-worker/lf-postgres/lf-redis/lf-clickhouse、newapi-dev、newapi-dev-redis、frpc；进程僵死时 unless-stopped 不会拉起。
3. 容器无内存上限，ClickHouse + 两个 node 前端 + OpenViking 抢占 15G 物理内存，swap 长期打满。
4. 7 个镜像使用 :latest，重建可能跨大版本。

## 四、兼容性

- Langfuse 镜像 tag 为 :3（浮动），ClickHouse 24.3 / PG16；升级前需确认 schema 迁移
- Langfuse 事件上传依赖 S3（minio），minio 不可用只影响事件上传，trace 主表仍可用
- lf-redis 未设 requirepass（仅内网，风险低）
- shuttle 改 env 必须 docker compose up -d --force-recreate
- 台式机 submodule 需先 git checkout -B lattice 再提交，否则 detached HEAD push 失败
