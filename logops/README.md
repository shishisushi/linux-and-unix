# logops

**一键交付的 nginx 日志分析服务**：一个静态课程站 + 一组 Shell 脚本 + 一套 Docker Compose。
目标是把“手工 tail 日志、复制粘贴到 Excel”变成三条命令：`init → deploy → analyze`。

> 课程设计：Ubuntu 22.04 + Docker 24 + Compose v2
> 分析对象：nginx `combined` 访问日志（支持 `.gz`，支持有/无 `$request_time`）
> 本仓库自带一份真实的现网样例 `data/samples/access.log`（6,837 行，来自宝塔后面的站点）。

---

## 1. 三条命令

```bash
git clone <repo> linux-and-unix && cd linux-and-unix/logops
chmod +x ./*.sh tools/*.sh
./init.sh
./deploy.sh --demo
```

打开：

- 站点：http://127.0.0.1:8080/
- 看板：http://127.0.0.1:8080/report/
- 报告：`out/report.md`、`out/summary.csv`

`./deploy.sh --demo` 会生成 300 条演示流量（含 302/404 样本），保证报告不是空的。
已有真实日志时，不必先生成流量，直接 `./analyze.sh --log <文件>`。

---

## 2. 架构

```text
浏览器 ──▶ :8080 [web: nginx-unprivileged, UID 101]
                    ├── site/    → /usr/share/nginx/html/
                    ├── out/     → /usr/share/nginx/html/report/ (ro)
                    └── data/logs→ /var/log/nginx/access.log
                                      │
                     cron ──▶ analyze.sh ──▶ report.md / CSV / 看板
                     cron ──▶ check.sh   ──▶ out/alert.log + exit 1
```

- **web**：nginx 直接托管静态站，产生标准 combined 日志；
- **analyze.sh**：宿主机上的 bash + awk，读日志、算指标、渲染报告；
- **check.sh**：磁盘/内存/容器/端口/日志文件巡检，异常写 `alert.log`；
- **deploy.sh**：build → up → 等 healthy → reload 配置 → 冒烟 → 可选分析；
- **install.sh**：断网机器导入离线镜像并启动。

---

## 3. 脚本一览

| 文件 | 用途 | 关键参数 |
|---|---|---|
| `init.sh` | 依赖检查、目录、`.env`、日志文件权限、cron | `--force` `--with-sample` `--install-cron` `--check` |
| `analyze.sh` | 解析日志、六类指标、报告、CSV、看板 | `--log` `--top` `--out` `--quiet` `--clean` |
| `check.sh` | 巡检与告警 | `--quiet` `--json` `--allow-absent` `--no-cooldown` |
| `deploy.sh` | 一键部署与失败回滚 | `--no-build` `--demo` `--keep` `--timeout` |
| `install.sh` | 离线镜像校验、导入、启动 | `--tar` `--sha256` `--verify-only` |
| `tools/loadgen.sh` | 生成演示流量 | `--url` `--requests` |
| `tests/run.sh` | 黄金测试（tiny / gz / 真实日志） | — |

`analyze.sh` 的退出码：`0` 成功、`2` 用法、`3` 输入、`4` 格式、`5` 输出。
所有脚本都支持 `--help`；缺参数统一 `exit 2`。

---

## 4. 真实日志基线（`data/samples/access.log`）

这份日志来自一个真实站点（宝塔面板后面），不是合成数据。它同时暴露了真实世界的坑：

| 指标 | 值 | 说明 |
|---|---:|---|
| 总行数 / 可解析 | 6,837 / 6,837 | 0 行结构损坏 |
| 非 HTTP 请求行 | 247 | TLS/SMB/RDP 探测，`method=-` |
| 状态码 | 200 890、400 278、404 5,654、405 14、408 1 | 无 3xx、5xx |
| 独立 IP | 1 | 全是 `10.0.0.1`，前面有反代/NAT |
| TOP URL | `/` 905 | 去 query 后 |
| 峰值 | 05:00 UTC，1,127 次 | 日志时区 `+0000` |
| `$request_time` | 不存在 | RT 指标显示 `n/a` |

完整对照值见 [`docs/access-baseline.md`](docs/access-baseline.md)，`tests/expected/access.metrics` 是测试断言。

> 这份日志里 404 占 82.7%，绝大多数是公网扫描（`/wp-admin`、`/.env`、`/SDK/...`）。
> 报告把“TOP 200 页面”和“TOP 404（扫描/坏链）”分开，避免把攻击路径当热门页面。

---

## 5. 宝塔（BT Panel）接入

默认日志路径通常是：

```text
/www/wwwlogs/<你的域名>.log
```

直接分析，不需要把日志搬进仓库：

```bash
./analyze.sh --log /www/wwwlogs/example.com.log --top 10 --out out
```

三个注意点（详细步骤见 [`docs/bt-panel.md`](docs/bt-panel.md)）：

1. **真实 IP**：如果所有请求都来自同一个内网地址（如 `10.0.0.1`），说明 nginx 前面还有反代/NAT。需要在 BT 的 nginx 配置里配 `set_real_ip_from` + `real_ip_header X-Forwarded-For`，或至少记录 `$http_x_forwarded_for`；否则“独立 IP”没有意义。
2. **日志格式**：BT 默认是 combined，没有 `$request_time`。要性能指标，就在 BT 的 `http` 段加一个 `log_format`（片段见 [`conf/bt-log-format.conf`](conf/bt-log-format.conf)），并把 XFF 放在 `$request_time` **前面**。
3. **时区**：这份样例是 `+0000`。报告按日志原时区统计，不会擅自换算；要北京时间就在展示层标注 `05:00 UTC = 13:00 CST`，不要改数字。

---

## 6. 配置（`.env`）

`init.sh` 从 `.env.example` 生成 `.env`，随机密码只存在本机：

| 键 | 默认 | 用途 |
|---|---|---|
| `WEB_PORT` | 8080 | 宿主机端口 |
| `TZ` | Asia/Shanghai | 容器时区 |
| `TOP_N` | 10 | TOP 表行数 |
| `DISK_THRESHOLD` / `MEM_THRESHOLD` | 80 / 90 | 巡检阈值 |
| `LOG_FILE` | data/logs/access.log | check/cron 用 |
| `OUT_DIR` | out | 报告目录 |
| `ALERT_COOLDOWN` | 1800 | 告警冷却秒数 |
| `MYSQL_*` | 随机 | 仅 `--profile db` 使用 |

`.env` 已在 `.gitignore` 中；不要提交。

---

## 7. 目录

```text
logops/
├── init.sh / analyze.sh / check.sh / deploy.sh / install.sh
├── Dockerfile / compose.yml / Makefile
├── lib/common.sh
├── conf/            nginx.conf、default.conf、cron、宝塔片段
├── site/            静态课程站（14+ URL）
├── templates/       看板模板
├── tools/           loadgen
├── tests/           tiny fixture、真实日志断言
├── data/samples/    真实日志样例
├── data/logs/       运行时 nginx 日志（Git 忽略）
├── out/             报告与看板（Git 忽略）
└── docs/            基线与宝塔接入
```

---

## 8. 常见问题

**容器反复重启，日志 `Permission denied`**
镜像里 nginx 是 UID 101；绑定挂载目录默认属于宿主机用户。`init.sh` 会预创建 `access.log`/`error.log` 并给 0666，通常不需要 sudo。若仍失败：

```bash
sudo chown -R 101:101 data/logs
docker compose restart web
```

**8080 被占用**
`init.sh` 会在 8080–8090 里挑空闲端口写进 `.env`；也可以手动改 `WEB_PORT` 后 `docker compose up -d`。

**`compose config` 报 `WEB_PORT 未设置`**
先执行 `./init.sh` 生成 `.env`。

**报告是空的**
新部署没有访问日志；用 `./deploy.sh --demo` 或：

```bash
./tools/loadgen.sh --url http://127.0.0.1:8080 --requests 300
./analyze.sh --log data/logs/access.log --top 10 --out out
```

**报告里 RT 是 `n/a`**
日志没有 `$request_time`。这是正常的：`combined` 格式本来就没有；要测响应时间就按 `conf/bt-log-format.conf` 加字段。

**`whoami` 不是 root**
这是预期结果：`docker compose exec web whoami` 应输出 `nginx`（UID 101）。

**cron 不执行**
`init.sh --install-cron` 会渲染绝对路径；也可以手动检查 `crontab -l`，日志在 `out/cron.log`。

---

## 9. 验收对照

| 验收项 | 本仓库对应 |
|---|---|
| 仓库可 clone / README 三条命令 | 本文件第 1 节 |
| init 幂等 | `./init.sh` 连跑两次，第二次跳过 `.env` |
| 缺依赖提示 | 没有 docker 时 `init.sh` 明确 exit 1 |
| analyze 参数与退出码 | `--help`、缺参 exit 2、缺日志 exit 3 |
| 指标正确 | `tests/run.sh` 对 6,837 行真实日志断言 |
| 报表完整 | `out/report.md` 8 段 + 4 个 CSV |
| 非 root / healthy | UID 101；`compose ps` healthy |
| 数据持久化 | `data/logs`、`out` 绑定挂载 |
| 巡检告警 | 停容器后 `./check.sh` exit 1，写 `out/alert.log` |
| 一键部署 | `./deploy.sh --demo`，从零到可访问 ≤10 分钟 |
| 镜像可重建 | 删掉本地镜像后重跑 `./deploy.sh`，从仓库现构建一遍并等 healthy，全程不依赖已导入的镜像包 |

---

## 10. 边界

这个项目**不是通用监控平台**：不做实时采集、不做时序库、不做多机集群、不做告警升级。
它只做“日志 → 报告 → 看板 + 基础阈值巡检”的闭环；真实站点接入时，请先解决反代 IP 与日志格式，再谈指标。

两条需要提前知道的边界：

- **日志轮转按修改时间判定**。`check.sh` 退出前按 `RETENTION_DAYS`（默认 7 天，`.env` 可覆盖）删除 `data/logs` 下超期的 `*.log`。规则只看 mtime：若站点连续多日没有写入，正在使用的 `access.log` 也会被删，而 nginx 仍持有已删除文件的句柄，日志不再落到目录里，下一次巡检的 `logfile` 项会报缺失。长期无人访问的场景，请把活动日志排除在匹配之外，或改成按天切分并在轮转后执行 `nginx -s reopen`。
- **RT 指标依赖 `$request_time`**。仓库自带的样例日志来自宝塔默认格式，没有这一列，`summary.csv` 的 `avg_rt_ms` 与 `p95_rt_ms` 只能是 `n/a`；按 `conf/bt-log-format.conf` 在站点侧追加字段并 reload 之后，新产生的日志才会有数值，已有日志不追溯。
