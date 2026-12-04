# 宝塔面板（BT Panel）接入指南

> 适用：站点由宝塔管理，nginx 访问日志在 `/www/wwwlogs/` 下。
> 目标：让 `analyze.sh` 直接读现网日志，不复制、不改日志内容。

---

## 1. 找到日志和格式

```bash
ls -lh /www/wwwlogs/ | head
head -n 1 /www/wwwlogs/example.com.log
```

典型 combined：

```text
10.0.0.1 - - [12/Aug/2026:06:48:01 +0000] "GET / HTTP/1.1" 200 91 "-" "Mozilla/5.0 ..."
```

字段：`$remote_addr - $remote_user [$time_local] "$request" $status $body_bytes_sent "$http_referer" "$http_user_agent"`。
如果行尾没有数字，说明没有 `$request_time`；`analyze.sh` 会把 RT 显示为 `n/a`，其余指标正常。

确认站点实际用的是哪个格式：

```bash
nginx -T 2>/dev/null | grep -E 'log_format|access_log'
```

---

## 2. 直接分析，不搬日志

```bash
cd /path/to/logops
sudo ./analyze.sh --log /www/wwwlogs/example.com.log --top 10 --out out
```

- 不需要把日志放进 `data/logs/`；`--log` 支持绝对路径；
- 支持 `.log.1`、`.log.gz`（`gzip -dc`）；
- 输出仍然在仓库的 `out/`，权限归执行用户；
- 如果用 cron，建议用能读日志的用户（root 或站点用户），并在 crontab 里写绝对路径。

如果遇到 `Permission denied`：

```bash
sudo -u www test -r /www/wwwlogs/example.com.log && echo readable
# 或者把执行用户加入能读日志的组，不要直接把日志 chmod 777
```

---

## 3. 先解决“真实 IP”

如果日志里 9 天都是同一个地址（例如 `10.0.0.1`），那不是只有一个访客，而是 nginx 前面还有一层：

- 宝塔的“反向代理”；
- Cloudflare / CDN；
- frp / nps / 路由器端口映射；
- Docker 网关 / 宿主机 nginx。

先确认代理链：

```bash
nginx -T 2>/dev/null | grep -E 'proxy_set_header|real_ip|listen|server_name'
curl -sI https://你的域名/ | head
```

### 3.1 配置可信代理

在 **http** 段加入（地址换成你确认的代理地址）：

```nginx
set_real_ip_from 10.0.0.1;
real_ip_header X-Forwarded-For;
real_ip_recursive on;
```

- **只填可信代理地址**，不要写 `0.0.0.0/0`，否则客户端可以伪造 XFF；
- Cloudflare 要用官方 IP 段，且源站最好只允许 Cloudflare 回源；
- 配好后 `nginx -t && nginx -s reload`，再看新日志的 `$remote_addr` 是否变成真实客户端。

### 3.2 至少把 XFF 记下来

即使暂时不改 realip，也建议在日志格式里保留 `$http_x_forwarded_for`，方便事后核对：

```nginx
log_format logops '$remote_addr - $remote_user [$time_local] "$request" '
                  '$status $body_bytes_sent "$http_referer" "$http_user_agent" '
                  '"$http_x_forwarded_for" $request_time';
```

**顺序很重要**：XFF 放在 `$request_time` 前面，`analyze.sh` 仍然用 `$NF` 取 RT；
如果放在最后，`$NF` 会变成 XFF，RT 指标就失效了。

---

## 4. 在宝塔里加自定义格式

1. 宝塔 → 网站 → 设置 → 配置文件；
2. 找到 `http { ... }`，在已有 `log_format` 后追加：

```nginx
log_format logops '$remote_addr - $remote_user [$time_local] "$request" '
                  '$status $body_bytes_sent "$http_referer" "$http_user_agent" '
                  '"$http_x_forwarded_for" $request_time';
```

3. 在对应 `server` 段把 `access_log` 指向新格式：

```nginx
access_log /www/wwwlogs/example.com.log logops;
```

4. 检查并重载：

```bash
nginx -t && nginx -s reload
tail -n 1 /www/wwwlogs/example.com.log
```

最后一行应该是 11 段左右、末尾是数字（RT）。如果末尾是 `"-"`，说明 XFF 为空但顺序正确；如果没有末尾数字，说明格式没生效。

> 不要直接覆盖宝塔自带的 `log_format main`，其他站点还在用。新增一个名字最稳。

---

## 5. 时区：不要悄悄换算

这份样例日志是 `+0000`。`analyze.sh` 的规则是：

- 按日志自身时区统计，报告头写 `log_timezone`；
- 05:00 的峰值就是 05:00（UTC），不会自动变成 13:00；
- 展示时可以在旁边标注“北京时间 13:00”，但不要改数字，否则和原始日志对不上。

如果希望以后都记北京时间：

```bash
timedatectl set-timezone Asia/Shanghai
# nginx 重新加载后，新日志的 $time_local 才会变成 +0800
```

**不要**把旧日志（+0000）和新日志（+0800）直接混在一个报告里比较小时分布；要么分开跑，要么先统一转换。

---

## 6. 轮转与历史日志

宝塔会按天切割日志。`analyze.sh` 支持：

```bash
./analyze.sh --log /www/wwwlogs/example.com.log.1.gz
./analyze.sh --log /www/wwwlogs/example.com.log
```

注意：Linux 上 `rm` 一个正在写的日志，nginx 仍持有文件描述符，磁盘不会立即释放。
正确做法是 `logrotate` 的 `copytruncate` 或 `postrotate` 里 `nginx -s reopen`；不要直接删。

---

## 7. cron

`init.sh --install-cron` 会渲染 `conf/logops.cron` 的绝对路径。宝塔环境下建议：

```cron
PATH=/usr/local/bin:/usr/bin:/bin
SHELL=/bin/bash
MAILTO=""
# logops-managed
*/5 * * * * cd /opt/logops && /usr/bin/flock -n /tmp/logops-check.lock /opt/logops/check.sh --quiet >> /opt/logops/out/cron.log 2>&1
10 7 * * * cd /opt/logops && /usr/bin/flock -n /tmp/logops-analyze.lock /opt/logops/analyze.sh --log /www/wwwlogs/example.com.log --top 10 --out /opt/logops/out >> /opt/logops/out/cron.log 2>&1
```

- `PATH` 必须显式写，cron 的 PATH 和交互 shell 不同；
- 命令用绝对路径，`cd` 到仓库根；
- `flock` 防止上一轮没跑完又起一轮；
- 输出重定向到文件，否则 cron 邮件/日志里看不到错误。

---

## 8. 安全与隐私

- 日志里会有扫描 payload（`/wp-admin`、`/.env`、TLS 二进制），报告只放截断、转义后的样例，不要原样粘贴；
- 真实日志可能含 IP、UA、URL 参数；对外提交报告前先脱敏；
- 不要为了“让指标好看”而删掉 404 扫描；正确做法是分表，而不是篡改数据；
- 这份样例已经提交在 `data/samples/access.log`，仅用于课程演示；生产日志不要直接进 Git。

---

## 9. 用样例验证

```bash
cd /path/to/logops
./analyze.sh --log data/samples/access.log --top 10 --out out
```

期望（与 `docs/access-baseline.md` 一致）：

```text
总请求 6837 / 非 HTTP 247 / 独立 IP 1
200 890 / 400 278 / 404 5654 / 405 14 / 408 1 / 5xx 0
峰值 05 点 1127
RT n/a
```

跑 `bash tests/run.sh` 会自动断言这些整数。
