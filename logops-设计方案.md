# logops 设计方案：以 nginx 站点为分析对象的日志分析服务

> 对应《Unix 与 Linux 系统》课程设计（Shell 与 Docker）
> 版本 v0.1 · 2026-12-04 · 用途：组内对齐 + 后续编码依据
> 说明：文中行数、工时为排期估算，不是验收指标；命令片段是设计示意，落地时以 ShellCheck 清零为准。

---

## 0. 结论先行

这份设计回答两个问题：**要写什么**、**代码怎么分模块**。先澄清一个定位：

**它不是 Prometheus/Grafana 那种通用监控软件**，而是一套以 nginx 访问日志为分析对象、以“一条命令交付”为目标的日志分析与运维巡检系统；监控只是其中 `check.sh` 这一小块。

先给结论：

1. **分析对象选“nginx 直接托管的静态课程站”最稳**。它满足题目 M3/M4 对 web 服务的全部要求，日志格式完全可控，10 分钟能部署完；反向代理 + 上游应用作为选做或答辩亮点，不作为主线。
2. **代码不要按“功能点”堆成一个大脚本，按生命周期分七块**：站点与日志源（S0）、公共库（L0）、初始化（M1）、分析引擎（M2）、镜像（M3）、编排（M4）、运维闭环（M5），外加离线交付（M6）与测试夹具（T0）。
3. **先冻结四个契约再并行**：日志格式、`.env` 键名、产物 schema、CLI 与退出码。五个人之所以能各写各的，靠的是契约，不是默契。

要写的东西共六类：

| 类别 | 具体内容 | 对应验收 | 估算量 |
|---|---|---|---|
| 被分析对象 | `site/` 静态课程站（14+ URL）、`conf/nginx.conf`、`conf/default.conf` | 演示④、M3 | 约 250 行 |
| 入口脚本 | `init.sh`、`analyze.sh`、`check.sh`、`deploy.sh`、`install.sh` | M1、M2、M5、选做 | 约 900 行 |
| 公共库 | `lib/common.sh`：日志、报错、依赖、加载 `.env`、等待健康、原子写 | 全部脚本 | 约 80 行 |
| 容器交付 | `Dockerfile`、`compose.yml`、`.dockerignore`、`.env.example` | M3、M4 | 约 150 行 |
| 数据与工具 | `tools/gen_log.sh`、`tools/loadgen.sh`、`data/samples/web.log.gz`、`data/samples/access.log` | M2 基线、演示、解析健壮性 | 约 150 行 + 样例 |
| 文档与证据 | README、8 节报告、PPT 10 页、装机卡、Q&A 卡、分工表、14 张验收截图 | 文档 10 分、答辩 25 分 | 约 6000 字 |

另外两类不是“必交”，但强烈建议：`tests/`（黄金输出，保证“误差为 0”可证明）和 `Makefile`（选做⑤，也方便自己）。

---

## 1. 题目拆解：从评分表倒推优先级

| 评分项 | 分值 | 拿分动作 | 证据 |
|---|---:|---|---|
| 过程与协作 | 25 | 四次检查点各 5 分；Git 小步提交、每人能解释自己的文件 | `git log`、周检查记录、互评 |
| 功能实现 | 40 | M1–M4 各 6 分，M5 与整体集成 16 分 | 现场六步演示 |
| 展示与答辩 | 25 | 8 分钟跑通、讲清三个取舍、答得出自己模块 | 彩排录屏、Q&A 卡 |
| 文档与报告 | 10 | README 可照做、报告 8 节完整、截图与数据真实 | README、报告、截图 |

由此得到编码优先级：

1. **analyze.sh**（演示第③步，M2 6 分，且报告里所有数字都来自它）
2. **compose + Dockerfile**（演示第④⑥步，M3/M4 12 分，决定服务能不能起来）
3. **check.sh + deploy.sh**（演示第⑤步与“一键”，M5 16 分）
4. **init.sh**（演示第②步的幂等，M1 6 分，但它是所有脚本的入口）
5. 选做（看板、多阶段、备份）与文档

### 1.1 一个必须先问清的歧义

任务书 4.1 写“提供五个可执行脚本”，但目录树只列了 4 个：`init.sh`、`analyze.sh`、`check.sh`、`deploy.sh`。第 5 个最可能是：

- `install.sh`：离线包安装（D 的分工表里明确有“离线包与 install.sh”）——**推荐按这个算**；
- 或选做③的 `backup.sh` / `restore.sh`。

建议 12.05 前向老师确认一句。无论按哪种口径，把 `install.sh` 作为第 5 个都不缺项；如果老师按 4 个算，多的脚本也不扣分。

### 1.2 它不是什么：与“监控软件”的边界

题目背景里有“巡检、cron 告警”，很容易把它理解成“做一个监控软件”。两者的差别主要在数据形态和交付目标：

| 维度 | 本项目 | 通用监控软件 |
|---|---|---|
| 数据 | nginx `access.log`，批处理 | metrics/logs/traces，持续采集 |
| 时效 | 每天一次或手动触发 | 秒级到分钟级 |
| 存储 | 文件 + CSV | 时序库 / ES |
| 告警 | 磁盘、内存、容器状态阈值 + cron | 规则引擎、去重、升级、多渠道通知 |
| 展示 | 静态看板 | 实时图表与查询 |
| 范围 | 单机、课程规模 | 多机、集群、长期保留 |
| 核心难点 | 可复现交付 + 分析口径正确 | 采集、存储、查询、告警平台 |

对照四条项目目标：

- ① 环境可复现、② 分析可信任、③ 服务可托管：这三条才是主线；
- ④ 运行可观测：只有 `check.sh` + cron 这一半，做的是最基础的阈值巡检，不是监控平台。

功能分 40 里，M2 分析 6 分、M3/M4 容器 12 分、M5 部署+巡检 16 分；真正与“监控告警”直接相关的只是 M5 里 check 的那一部分（粗略一半）。如果按“监控软件”的思路去做采集器、时序库、告警引擎，会挤掉 analyze 的核对时间和 10 分钟交付，反而丢大分。

所以报告第 1 节“明确不做什么”要写清楚：不做实时采集、不做通用告警平台、不做多机集群、不做长期指标存储；只做“日志 → 报告 → 展示 + 基础巡检”的闭环。把边界写清楚，比多做一个用不上的采集器更加分。

---

## 2. 分析对象：把“nginx 架构的网站”定义清楚

### 2.1 三种可选形态

| 形态 | 拓扑 | 日志特征 | 优点 | 风险 | 结论 |
|---|---|---|---|---|---|
| **V1 静态站** | 单 nginx 容器，托管 HTML/CSS/JS | 一份 combined 日志 | 可控、可复现、镜像小、非 root 简单 | 纯静态站很少自然产生 5xx | **主线** |
| V2 反代 + 上游 | nginx 容器 + 应用容器 | nginx access 日志 + 上游日志，可记 `$upstream_response_time` | 更像真实生产架构，可讲 502/超时 | 健康检查语义（nginx 200 不代表上游好）、启动顺序、日志双份 | 选做/答辩亮点 |
| V3 现网日志 | 不部署站点，只拿现成日志分析 | 格式、时区、代理链不确定 | 数据真实 | 不可复现、隐私、格式要适配 | 只作补充数据 |

题目 M3/M4 只要求“一个 web 服务 + 挂载日志与配置”，V1 完全满足。“nginx 架构”的实质是**请求先到 nginx、由 nginx 产生标准访问日志**，V1 已经具备；不要在 4 周里为了“看起来像架构”引入上游应用，把 10 分钟部署和健康检查搞复杂。

如果时间富余，V2 的最小加法是：加一个 `app` 服务（任意返回 JSON 的小服务），nginx `location /api/ { proxy_pass http://app:8000; }`，日志格式追加 `$upstream_response_time`；默认仍只起 web，用 `--profile proxy` 启用。这样答辩时能讲“反代场景下 5xx 该看哪一段”，但不影响主线验收。

### 2.2 站点信息架构：让 TOP10 有内容

纯静态站如果只有 3 个页面，TOP10 表会很空，报告也不好看。建议至少 14 个可访问 URL，覆盖 200/302/304/404：

| 路径 | 内容 | 预期状态码 | 作用 |
|---|---|---|---|
| `/` | 首页：课程简介、最新通知、报告入口 | 200 | 主入口 |
| `/courses/index.html` | 课程列表 | 200 | 列表页 |
| `/courses/unix.html` 等 4 页 | 课程详情 | 200 | TOP10 多样性 |
| `/news/index.html`、`/news/2026-12-01.html` | 通知列表与详情 | 200 | 内容页 |
| `/download/index.html` | 资料下载（目录索引） | 200 | 目录页 |
| `/about.html` | 关于/联系方式 | 200 | 静态页 |
| `/old-index.html` | 旧链接 | 302 → `/` | 3xx 样本 |
| `/assets/css/site.css`、`/assets/js/app.js`、`/assets/img/logo.svg` | 静态资源 | 200/304 | 304 与流量 |
| `/courses/old.html`、`/news/2025-06-01.html` | 故意保留的坏链 | 404 | 404 样本 |
| `/report/` | 数据看板 | 200 | 选做④ |
| `/healthz` | 健康检查 | 200，且不记日志 | M4 |
| `/demo/500`（可选，仅演示配置挂载） | 故障注入 | 500 | 5xx 演示 |

注意：纯静态站的 5xx 不会自然出现。**5xx 指标靠 E 的样例日志覆盖**；现场演示若想看到 5xx，可临时挂载 `conf/demo.conf` 打开 `/demo/500`，并在讲解时说明这是故障注入端点，不是真实错误。

### 2.3 日志格式契约（全项目第一重要）

`conf/nginx.conf` 里固定如下格式，任何脚本、样例日志、现网日志都必须对齐：

```nginx
log_format logops '$remote_addr - $remote_user [$time_local] "$request" '
                  '$status $body_bytes_sent "$http_referer" "$http_user_agent" '
                  '$request_time';
access_log /var/log/nginx/access.log logops;
```

字段对应关系（**注意 `$time_local` 中间有一个空格**）：

| 字段 | 内容 | 示例 |
|---|---|---|
| `$1` | 客户端 IP | `192.0.2.10` |
| `$2` `$3` | ident、remote_user | `- -` |
| `$4` | 时间前半段 | `[04/Dec/2026:20:26:27` |
| `$5` | 时区后半段 | `+0800]` |
| `$6` | 请求行开头 | `"GET` |
| `$7` | 路径（含 query） | `/courses/unix.html?from=home` |
| `$8` | 协议结尾 | `HTTP/1.1"` |
| `$9` | 状态码 | `200` |
| `$10` | 响应字节 | `5321` |
| `$11` `$12` | referer、UA（各自带引号） | `"-" "Mozilla/5.0 ..."` |
| `$13` | 响应时间（秒） | `0.003` |

三条硬规则：

1. **请求行必须带引号**，字段边界以引号为准，不能靠数空格：请求行为 `"-"` 时后续字段会整体前移，UA 里的空格也会让按空白计数的做法失效；
2. **推荐把 `$request_time` 追加在最后**：前 9 列与标准 combined 兼容，附录 A.2 的 `$7`/`$9` 写法仍然成立；但如果拿到的现网日志没有这一列，`analyze.sh` 要能降级（RT 显示 `n/a`），不能报错——工作区的 `access.log` 正是这种格式；
3. **全站只留一处 `access_log`**，避免 http 级与 server 级各记一遍导致“总请求数翻倍”。

另外三个细节：

- 如果站点前面有反向代理，建议在格式里追加 `"$http_x_forwarded_for"`，并放在 `$request_time` **之前**——这样 `$NF` 仍然是 RT，5.1 的解析器不用改；反过来把 XFF 放最后，`$NF` 就变成 XFF，RT 会失效。

- `/healthz` 必须 `access_log off;`，否则 compose 每 10 秒一次健康检查会持续污染统计（一天 8640 条）；
- 如果将来前面加了 CDN/SLB，`$remote_addr` 会变成代理 IP，“独立 IP”和“TOP IP”全失真。要么配 `real_ip` 模块 + `set_real_ip_from`，要么明确改用 `$http_x_forwarded_for` 并在报告里注明口径。

### 2.4 日志从哪来

| 来源 | 路径 | 用途 | 注意 |
|---|---|---|---|
| 容器实时日志 | `data/logs/access.log` | 主数据源 | 绑定挂载，容器删了也不丢 |
| 合成样例 | `data/samples/web.log.gz` | 课程站业务指标、演示、性能 | 10 万行、可复现；含 3xx/5xx |
| 现网样例 | `data/samples/access.log` | 解析健壮性、安全扫描分析 | 工作区实测 6,837 行；无 RT、+0000、单 IP、404 占 82.7%；不要当业务基线 |
| 轮转日志 | `access.log.1`、`access.log.*.gz` | 历史回看 | `analyze.sh` 输入层要支持 `.gz` |
| 压测/演示流量 | `tools/loadgen.sh` | 刚部署时让报告非空 | 明确标注“演示流量”，不伪装成真实访问 |
| 外部现网 | 教师/学校提供 | 真实性加分 | 需确认格式、时区、隐私，且不要提交进仓库 |

样例日志不要用均匀随机数生成，否则报告很无聊。让 E 用带种子的 awk 生成 7 天、10 万行，包含：

- 昼夜曲线：9–11 点、14–16 点、19–21 点高，2–5 点低；
- 状态分布：200 约 85%，304 约 8%，404 约 4%，302 约 1%，5xx 集中在某天 10:00–11:00 的一个“故障窗口”；
- 少量畸形行（约 0.05%）：`"-"` 请求行、缺字段、空行，用来证明解析器健壮；
- 路径权重按 2.2 的站点结构分配，UA 用 5–6 种常见值。

生成器要**可复现**：`srand(42)` + 固定参数，同一命令每次产出同样内容，黄金测试才有意义。

#### 2.4.1 工作区 `access.log` 的实测画像

我直接分析了工作区这份 `access.log`（6,837 行、891 KB、9 天）。这是你现有站点的真实日志，不是合成样本；从流量构成看，**公网自动化扫描占了绝大多数**——200 响应是 91/92 字节的极简首页，404 占 82.7%，TOP 命中大多是 `/wp-admin/install.php`、`/.env`、`/SDK/webLanguage` 这类探测路径，58.87% 的 UA 是 `-`。这组数字对课程项目反而更有用：它逼着解析器面对真实世界的脏流量。详细对照值放在 [docs/access-baseline.md](docs/access-baseline.md)。

| 项 | 实测 | 对设计的含义 |
|---|---|---|
| 规模 | 6,837 行 / 891,126 B / 9 天（08-12 06:48 → 08-20 09:17） | 比 10 万行合成样本小，适合当真实性样本，不适合压性能 |
| 格式 | nginx combined 9 字段，**无 `$request_time`** | RT 指标必须可降级为 `n/a` |
| 时区 | 全部 `+0000` | 报告头必须写日志时区；不能默认 `+0800` |
| 来源 IP | 仅 `10.0.0.1`，9 天不变（反代/NAT 前置） | 先查 `X-Forwarded-For`；不修的话“独立 IP”只能是 1 |
| 状态码 | 200 890 / 400 278 / 404 5,654 / 405 14 / 408 1；无 3xx、5xx | 5xx 段写“0”，不能编造；404 是主旋律 |
| 流量 | 1,071,085 B，均值 156.7 B，最大 568 B；首页 91/92 B | 如果首页不应是占位页，先核对 `server_name`/`root` |
| 静态资源 | 9 天没有一条 CSS/JS/图片成功（255 条资源请求均非 200） | 若站点本应有前端资源，说明 vhost 或 root 可能指错 |
| TOP URL | `/` 905、`/favicon.ico` 186、`/wp-admin/install.php` 101、`/SDK/webLanguage` 96 | TOP10 大多是扫描路径，不能直接叫“热门页面” |
| 时段 | 05:00 UTC 峰值 1,127（16.48%），09:00 512，10:00 465 | 峰值按日志原时区统计，报告注明 UTC |
| 数据质量 | 247 条（3.61%）请求行不是 HTTP；244 条为 400；12 条 absolute-form；245 条带 query | 解析器要先分类，再统计，不能假设“每行都是正常请求” |
| UA | `-` 4,025（58.87%）；Bytespider 409 | UA 分析只能当参考，不能当访客画像 |

这份日志直接推翻了四个“干净日志”假设，设计必须容错：

1. **不是所有日志都有 `request_time`**：`rt` 取不到就置空，`summary.csv` 写 `request_time_available,0`，RT 两行写 `n/a`，其余六类指标照常；
2. **时间不一定是 `+0800`**：按日志自身时区统计，报告头写 `log_timezone`；我们的 nginx 设 `+0800`，但导入现网日志时不能默认；
3. **请求行不一定是 HTTP**：TLS ClientHello、SMB、RDP cookie 都会被 nginx 记成一行，必须先用方法白名单正则分类，`method="-"` 的行不进入 TOP 页面，但状态码仍计入分布；
4. **单 IP 不等于单访客**：`10.0.0.1` 连续 9 天不变，基本可以断定前面有反向代理/NAT。先跑 `nginx -T | grep -E 'real_ip|forwarded'`，确认是否已有 `set_real_ip_from` + `real_ip_header X-Forwarded-For`；没有就补上，或至少把 `$http_x_forwarded_for` 加进日志。否则“独立 IP”和“TOP IP”这两项在报告里没有解释力。

站点这边还有两个值先核对，不要直接当成结论：

- 如果首页预期是完整页面，91/92 字节更像占位页或默认站点，先看 `server_name`、`root` 和实际 `curl -I`；
- 9 天没有一条成功的静态资源请求，如果站点本应有 CSS/JS/图片，同样说明这个 vhost 可能不是你以为的那个。

样例仍然分两套，各司其职：

- `data/samples/access.log`：你的真实站点样本（扫描占比高），用来证明解析健壮性、做“异常请求/扫描面”分析；
- `data/samples/web.log.gz`：合成课程站样本，用来出六类业务指标、演示 3xx/5xx 和 10 万行性能。

如果课程交付直接把你这个站点容器化，2.2 的页面清单要换成它的真实路由；如果只拿这份日志做“现网数据”、课程演示另做站，就按两套样例分工，报告里写清楚哪份是真实流量、哪份是演示流量。

### 2.5 如果要用现网 nginx 日志

先做五项确认，再决定改哪里：

1. `nginx -T | grep -A3 log_format`：是 combined、main，还是自定义/JSON？
2. 时区：日志里是 `+0800` 还是 `+0000`？报告“高峰时段”直接受它影响；
3. 代理链：前面有没有 CDN/SLB？有就配 realip，否则 IP 指标无意义；
4. 体量：单文件多大？超过 1 GB 仍可流式处理，但建议按天拆分或加 `--since/--until`；
5. 隐私：IP、UA、URL 里的手机号/学号是否需要脱敏；真实日志不要进 Git。

适配点只有一个：`analyze.sh` 里的 `parse_line()`（见 5.1）。**输入层、聚合层、渲染层都不动**——这是把解析独立成一段的原因。

---

## 3. 总体架构与数据流

```text
                 ┌────────────────────────── Ubuntu 22.04 主机 ──────────────────────────┐
                 │                                                                        │
 浏览器/curl ───▶│  :8080 ──▶ [web 容器：nginx-unprivileged, UID 101]                     │
                 │              ├── site/    → /usr/share/nginx/html/                     │
                 │              ├── out/     → /usr/share/nginx/html/report/  (只读)       │
                 │              └── data/logs→ /var/log/nginx/  (access.log / error.log)  │
                 │                              │                                         │
                 │                              ▼                                         │
                 │  cron ──▶ analyze.sh ──▶ out/{report.md, summary.csv, *.csv, index.html}│
                 │  cron ──▶ check.sh   ──▶ out/alert.log + exit 1                        │
                 │  deploy.sh：init 检查 → build → up → 等 healthy → (演示流量) → analyze   │
                 └────────────────────────────────────────────────────────────────────────┘
```

运行时序（也是现场演示的顺序）：

1. `init.sh`：检查依赖、建目录、生成 `.env`、预创建可写的日志文件；
2. `deploy.sh`：`compose config` 校验 → `build` → `up -d` → 轮询健康状态；
3. 浏览器访问 `http://主机:8080/`，nginx 把请求写进 `data/logs/access.log`；
4. `analyze.sh`：读日志 → 归一化成事实表 → 聚合 → 渲染报告与看板；
5. nginx 通过只读挂载把 `out/` 作为 `/report/` 提供出去；
6. `check.sh` 由 cron 每 5 分钟跑一次，异常写 `out/alert.log` 并以非 0 退出；
7. `install.sh` 在断网机器上导入镜像，重复 2–4 步。

**关键点：分析脚本运行在宿主机，不在容器里。** 这样它不受镜像体积、容器权限、时区的影响，也符合“Shell 脚本 + 容器服务”的课程定位；容器只负责“产生日志”和“展示报告”。

---

## 4. 代码模块划分

### 4.1 目录结构

```text
logops/
├── init.sh                  # M1 初始化：依赖、目录、.env、日志文件权限、cron
├── analyze.sh               # M2 分析引擎：解析 → 聚合 → 渲染
├── check.sh                 # M5 巡检：磁盘/内存/容器/端口/新鲜度
├── deploy.sh                # M5 一键部署：build → up → healthy → 报告
├── install.sh               # M6 离线安装：校验 sha256 → docker load → up
├── Dockerfile               # M3 非 root 镜像
├── compose.yml              # M4 编排：卷、端口、健康检查、日志上限
├── Makefile                 # 选做⑤：build/up/check/report/test
├── .env.example             # 配置模板（不含真实密码）
├── .gitignore / .dockerignore
├── lib/
│   └── common.sh            # L0 公共函数
├── conf/
│   ├── nginx.conf           # log_format、temp 路径、include
│   ├── default.conf         # server 块：8080、/healthz、缓存、302/404
│   ├── demo.conf            # 可选：/demo/500，仅演示挂载
│   └── logops.cron          # cron 模板（绝对路径 + PATH + flock）
├── site/                    # 静态课程站（HTML/CSS/SVG）
├── templates/
│   └── dashboard.html       # 看板模板，analyze.sh 复制到 out/index.html
├── tools/
│   ├── gen_log.sh           # 样例日志生成器（固定种子）
│   └── loadgen.sh           # 演示流量（curl 循环，无外部依赖）
├── tests/
│   ├── run.sh               # 黄金测试入口
│   ├── fixtures/tiny.log    # 20 行手工构造 + 畸形行
│   └── expected/summary.csv # 黄金输出（人工核对过）
├── data/
│   ├── logs/                # 运行时挂载，Git 忽略
│   └── samples/
│       ├── access.log       # 现网/蜜罐样本（6,837 行，真实格式）
│       └── web.log.gz       # 合成课程站样本（10 万行）
├── out/                     # 运行时产物，Git 忽略
├── dist/                    # 离线包，Git 忽略
├── docs/
│   ├── report.md            # 8 节设计报告源文件
│   ├── access-baseline.md   # access.log 实测基线与口径说明
│   ├── screenshots/         # 14 项验收截图
│   └── qa.md                # 12 问 Q&A 卡
└── README.md
```

### 4.2 模块清单

| ID | 主要文件 | 职责（一句话） | 输入 → 输出 | 依赖 | 主责 | 怎么验收 |
|---|---|---|---|---|---|---|
| S0 | `site/`、`conf/nginx.conf`、`conf/default.conf` | 被分析的 nginx 站点，定义唯一日志格式与健康端点 | 页面资源 → `access.log` | — | D | `curl` 各页状态码符合 2.2；日志 13 列 |
| L0 | `lib/common.sh` | 统一日志、报错、依赖检查、加载 `.env`、等待健康、原子写 | 无 → 函数库 | — | C/E | `shellcheck` 0 告警；4 个脚本都 source 它 |
| M1 | `init.sh` | 依赖检查、建目录、生成 `.env`、预创建可写日志、可选装 cron | `.env.example` → `.env`、目录、占位日志 | L0 | E | 连跑两次幂等；缺 docker 明确退出 1 |
| M2 | `analyze.sh` | 日志解析与六类指标，产出报告、CSV、看板 | 日志（含 `.gz`）→ `report.md` + 4 个 CSV + `index.html` | L0、awk/sort | C | 与手工核对 0 误差；缺参退出 2 |
| M3 | `Dockerfile`、`.dockerignore` | 非 root 镜像、时区、健康检查、体积 | `site/`、`conf/` → `logops-web:1.0` | S0 | D | `whoami` 为 nginx/101；镜像 <300 MB |
| M4 | `compose.yml` | 端口、卷、健康检查、日志上限、可选 db | `.env` → 运行栈 | M3 | D | `compose config` 通过；`ps` 显示 healthy |
| M5 | `check.sh`、`deploy.sh` | 巡检告警；一键部署与失败回滚 | `.env`、compose → `alert.log`、退出码、访问地址 | M1/M2/M4 | E/A | 停容器后 `check.sh` 退出 1；10 分钟通 |
| M6 | `install.sh`、`Makefile` | 断网导入镜像并校验；四个 make 目标 | 镜像 tar + sha256 → 已加载镜像 | M3/M4 | D | 干净机器 `install.sh` 后能 `compose up` |
| T0 | `tests/`、`tools/` | 夹具、黄金输出、样例日志、演示流量 | 固定种子 → 可复现数据 | M2 | E/C | `make test` 通过；两次生成 md5 相同 |

### 4.3 依赖关系与关键路径

```text
E: gen_log + 样例 ──▶ C: analyze.sh ──┐
                                      ├──▶ A: deploy.sh ──▶ 六步演示（A/B）
D: Dockerfile + compose ──────────────┘
        │
        └──▶ E: init.sh / check.sh ──▶ cron 告警
B: PPT / 装机卡 / 迁移 ◀── 各人截图与讲稿
```

关键路径只有一条：**样例日志 → analyze → 镜像/编排 → init/check → deploy → 彩排**。任何一环晚一天，后面全顺延。所以：

- E 的样例日志必须在 12.05 前交付，哪怕先给 1 万行；
- C 的 `analyze.sh` 在 12.08 前必须能跑通样例，否则 D 的镜像没有“分析”可演示；
- 12.05 冻结契约（见第 6 节），之后改字段要全员同步。

### 4.4 另一种切法：按运行阶段

| 阶段 | 命令 | 发生什么 | 产物 |
|---|---|---|---|
| 初始化 | `./init.sh` | 环境与配置就绪 | `.env`、目录、占位日志 |
| 构建 | `docker compose build` | 站点与配置进镜像 | `logops-web:1.0` |
| 运行 | `./deploy.sh` | 起容器、等健康、出报告 | 可访问的 `:8080` |
| 产生数据 | 浏览器 / `tools/loadgen.sh` | nginx 写访问日志 | `data/logs/access.log` |
| 分析 | `./analyze.sh` | 解析、聚合、渲染 | `out/report.md`、CSV、看板 |
| 巡检 | `./check.sh`（cron） | 阈值判定与告警 | `out/alert.log`、退出码 |
| 交付 | `make save` + `./install.sh` | 离线打包与导入 | `dist/*.tar.gz`、sha256 |

---

## 5. 核心模块设计

### 5.1 analyze.sh（最核心，约 300–350 行）

#### 5.1.1 CLI 契约

```bash
./analyze.sh --log data/logs/access.log --top 10 --out out
./analyze.sh --log data/samples/web.log.gz --top 20 --out out --quiet
./analyze.sh --help
```

| 参数 | 必填 | 默认 | 说明 |
|---|---|---|---|
| `--log FILE` | 是 | 无 | 普通日志或 `.gz`；不存在/不可读/为空 → 退出 3 |
| `--top N` | 否 | 10 | 1–100 的整数；非法 → 退出 2 |
| `--out DIR` | 否 | `out` | 不存在则创建；不可写 → 退出 5 |
| `--quiet` | 否 | 关 | 只输出错误，进度不打印 |
| `--clean` | 否 | 关 | 清掉上次的 `.facts.tsv` 再跑 |
| `--help` | 否 | — | 打印用法并退出 0 |

缺 `--log`、缺参数值、未知选项，统一打印 usage 到 stderr 并 `exit 2`。这是验收第 4 项，必须现场可演示。

退出码约定：`0` 成功；`1` 运行时错误（如临时文件失败）；`2` 用法错误；`3` 输入不存在/为空；`4` 格式完全不匹配（解析器可接受的行 <50%）；`5` 输出不可写。

#### 5.1.2 四段流水线

```text
① 预检     文件存在、非空、可读；out 可写；awk/sort/gzip 存在
② 归一化   单遍 awk：原始行 → out/.facts.tsv（8 列，制表符分隔）
③ 聚合     每个指标一条管道，读 facts.tsv；外部 sort 控制内存
④ 渲染     report.md + summary.csv + top_urls.csv + status.csv + hourly.csv + index.html
           全部先写临时文件，再 mv 原子替换
```

为什么要有 `.facts.tsv`：

- **可复核**：老师随机指一个指标，可以直接 `grep` 事实表解释；
- **只解析一次**：六类指标不用六次读原日志，`.gz` 也只解压一次；
- **内存有界**：TOP URL/IP 用 `sort | uniq -c` 外部排序，不把百万 URL 塞进 awk 数组；
- **代价**：多占几 MB 磁盘（10 万行约 6 MB），`out/.facts.tsv` 隐藏且可随时删。

#### 5.1.3 解析难点与实现

不能直接用 `$7`/`$9` 做唯一依据：请求行可能是 `"-"`（后续字段整体前移）、UA 含空格、字段可能缺失。正确做法是**按双引号切分**，再取引号外的部分：

```awk
# 输入：一行 nginx combined + request_time；输出：8 列 TSV
BEGIN { OFS = "\t" }
{
  if ($0 == "") { skip++; next }
  n = split($0, q, "\"")
  if (n < 3) { skip++; next }

  head = q[1]; req = q[2]; tail = q[3]
  ip = head; sub(/[[:space:]].*/, "", ip)

  # 取 [dd/Mon/yyyy:HH:MM:SS +0800] 里的时间，避免正则区间 {2}（mawk 不支持）
  p = index(head, "["); if (!p) { skip++; next }
  t = substr(head, p + 1)
  p = index(t, "]");    if (!p) { skip++; next }
  t = substr(t, 1, p - 1)
  sub(/[[:space:]].*$/, "", t)    # 去掉 " +0800"，只留 dd/Mon/yyyy:HH:MM:SS

  sub(/^[[:space:]]+/, "", tail)
  split(tail, a, /[[:space:]]+/)
  status = a[1]; bytes = a[2]

  if (length(t) != 20 || status !~ /^[0-9][0-9][0-9]$/) { skip++; next }
  if (bytes !~ /^[0-9]+$/) bytes = 0

  method = "-"; path = "-"
  if (req ~ /^(GET|HEAD|POST|PUT|DELETE|OPTIONS|PATCH|TRACE|CONNECT|PRI) [^ ]+ HTTP\/[0-9.]+$/) {
    split(req, r, /[ ]+/)
    method = r[1]; path = r[2]
    if (path ~ /^[a-zA-Z][a-zA-Z0-9+.-]*:\/\//) { path = "-" }  # absolute-form 代理请求
    if (path == "*") { path = "-" }                           # PRI * HTTP/2.0
    sub(/\?.*/, "", path)          # 去掉 query，TOP URL 按路径统计
  }

  rt = $NF                        # request_time 在最后；没有则非数字
  if (rt !~ /^[0-9]+(\.[0-9]+)?$/) rt = ""

  print ip, substr(t, 1, 11), substr(t, 13, 2), method, path, status, bytes, rt
}
END { printf "%d\n", skip > "/dev/stderr" }
```

事实表列：`ip  date(dd/Mon/yyyy)  hour(HH)  method  path  status  bytes  rt`。

方法白名单这一层很关键：工作区的 `access.log` 里有 247 条请求行不是 HTTP（TLS ClientHello、SMB 协商、RDP cookie 都被 nginx 记成了一行），还有 12 条 `GET http://host/...` 的 absolute-form 代理请求。它们会被归成 `method=-, path=-`：**状态码照常进入分布，但不进入 TOP 页面**，否则 TOP10 会被二进制 payload 污染。`PRI * HTTP/2.0` 的 `*` 也按非页面处理。

注意区分两类“异常”：

- **可按引号解析、但不是 HTTP**：计入 `invalid_requests`，正常出报告，不触发退出 4；
- **连引号结构都不对**：才算格式错误，按 5.1.1 的阈值退出 4。

几个容易错的点：

- `length(t) != 20` 依赖 nginx 的 `dd/Mon/yyyy:HH:MM:SS` 固定格式，比正则区间更可移植；
- `$NF` 取 `request_time`，日志没这个字段时是 `"..."`，校验为非数字就置空，RT 指标显示 `n/a`；
- 不用 `gawk` 的 `match(s, re, arr)`，Ubuntu 默认是 mawk，三参数 `match` 不可用；
- `status` 只认三位数字；连状态码都取不到的行才计入 `skipped`，非 HTTP 但状态码正常的行不算 skipped；
- `LC_ALL=C` 固定排序与字符比较，避免不同机器 locale 导致 TOP 并列顺序不同。

#### 5.1.4 指标定义（必须写进报告，否则“核对”没有共同口径）

前六项是题目要求的六类，后六项是加分或数据质量项：

| # | 指标 | 口径与算法 | 注意事项 |
|---|---|---|---|
| 1 | 总请求数 | 可按引号解析的行数（`wc -l .facts.tsv`） | 不含 healthz；含静态资源；247 条非 HTTP 也算“请求”，另列 invalid |
| 2 | 独立 IP | `ip` 去重计数 | 工作区样本只有 1 个 IP；有代理/NAT 时指标退化，报告必须注明 |
| 3 | TOP N URL | 只统计 `path != "-"` 的请求；次数降序，相同按路径字节序升序 | 已去 query；报告分“TOP 页面（200）”和“TOP 404”，不把扫描路径叫热门页面 |
| 4 | 状态码分布 | 精确三位码 + 2xx/3xx/4xx/5xx 汇总，百分比保留 2 位 | 304 计入请求但字节为 0；除数用总请求数 |
| 5 | 5xx 明细 | 按 `status + path` 聚合，附首次/末次时间、样例行 | 工作区样本为 0；报告写“0”，不要写 n/a |
| 6 | 小时趋势 | `hour` 0–23 合并跨天计数，找峰值小时与占比 | 按日志自身时区统计；样本是 +0000，nginx 是 +0800 |
| 7 | 总流量 | `bytes` 求和，格式化为 KB/MB/GB | 304 为 0；不含响应头 |
| 8 | 平均 / P95 响应时间 | `rt` 排序后取均值与 95 分位，秒转毫秒 | 依赖 `$request_time`；缺失显示 n/a |
| 9 | TOP IP | `ip` 计数降序 | 与独立 IP 对照，能看出“少数 IP 刷量” |
| 10 | 404 TOP | 4xx 中 404 的 `path` 聚合 | 用来找坏链；扫描流量大时先排除已知攻击前缀 |
| 11 | 非 HTTP 请求 | `method == "-"` 的行数、占比、状态码分布 | 样本 247 条（3.61%），主要是 TLS/SMB/RDP 探测 |
| 12 | 扫描/异常占比（可选） | 404 中命中 `wp-`、`.php`、`.env`、`admin` 等启发式的比例 | 样本约 67.7%；只能当启发式，不下安全结论 |

手工核对命令（报告第 6 节与现场抽查用）：

```bash
L=data/logs/access.log
wc -l < "$L"                                             # 总请求
awk '{print $1}' "$L" | sort -u | wc -l                  # 独立 IP（干净日志下）
awk '{print $7}' "$L" | sed 's/?.*//' | sort | uniq -c | sort -rn | head -10
awk '{print $9}' "$L" | sort | uniq -c | sort -k2,2
awk -F'[][]' '{split($2,a,":"); print a[2]}' "$L" | sort | uniq -c | sort -n
```

注意：这些“手工命令”只对**干净、无畸形行**的日志成立；有 `"-"` 请求行时 `$7/$9` 会错位，正好用来证明为什么脚本要按引号解析。现场核对时先说明这一点，比背数字更加分。

拿工作区的 `access.log` 实测：`wc -l` 得 6,837；但 `$7` 会把 TLS 二进制当成 URL，`$9` 在 247 条非 HTTP 行上整体错位。脚本的正确口径是“按引号解析出 6,837 条请求，其中 6,590 条是合法 HTTP、247 条是 invalid”，两组数字都要出现在报告里，不能只报一个总数。

#### 5.1.5 输出物 schema

`report.md` 固定 8 段，顺序不要变，方便老师对照：

```text
# 课程网站访问分析报告
- 生成时间 / 日志文件 / 格式 / 日志时区 / 有效行 / 跳过行 / 非 HTTP 请求 / 时间范围 / 主机 / 脚本版本
## 1. 核心指标（六类一表）
## 2. TOP 10 页面（200）与 TOP 10 404
## 3. 状态码分布
## 4. 5xx 明细
## 5. 访问时段分布（0–23 点，ASCII 柱状）
## 6. 流量与响应时间
## 7. 数据质量（跳过行、非 HTTP 行、格式异常样例 3 条、首末时间）
## 8. 复现方式（完整命令）
```

`summary.csv` 用 `metric,value` 长表，UTF-8 带 BOM（Excel 直接双击不乱码）：

```csv
metric,value
generated_at,2026-12-20T07:45:12+08:00
log_file,data/logs/access.log
log_format,combined+rt
log_timezone,+0800
request_time_available,1
total_requests,10240
invalid_requests,0
unique_ips,1287
top_url,/courses/unix.html
top_url_hits,1832
status_2xx,9130
status_3xx,420
status_4xx,610
status_5xx,80
peak_hour,10
peak_hour_requests,1640
total_bytes,73400320
avg_rt_ms,12.4
p95_rt_ms,48.0
```

另外三个文件给看板和二次分析用：

| 文件 | 列 | 用途 |
|---|---|---|
| `top_urls.csv` | `rank,url,hits,share_pct,unique_ips` | TOP 表、看板 |
| `status.csv` | `status,count,share_pct` | 状态码表、看板 |
| `hourly.csv` | `hour,requests` | 时段柱状图 |

CSV 写入规则：含逗号/引号/换行的字段加双引号并转义 `"`；所有文件带 BOM；浮点统一 `%.2f`。**整数计数不允许四舍五入**，这是“误差 0”的判定基础。

看板只用原生 JS + `fetch` 读这四个本地 CSV，不引 CDN、不引图表库，断网也能用；`out/index.html` 由 analyze 从 `templates/dashboard.html` 复制，刷新页面就是最新数据，不需要重建镜像。

#### 5.1.6 边界与异常

| 场景 | 行为 |
|---|---|
| 日志为空（0 字节） | 打印“日志为空，请先访问站点或检查挂载”，退出 3 |
| 解析器可接受的行 <50% | 打印前 3 条转义样例与格式提示，退出 4 |
| 非 HTTP 请求行（TLS/SMB/RDP 探测） | 计入 `invalid_requests`；`method/path=-`，状态码照常统计，不退出 4 |
| 无法解析率 5%–50% | 正常出报告，stderr 警告，报告第 7 段列出 |
| 没有 5xx | 第 4 段写“本期 0 条”，不省略章节 |
| 没有 `request_time` | RT 两行写 `n/a`，`request_time_available=0`，其余指标正常 |
| 单 IP / 全 404 | 正常出报告；结论注明“疑似代理或扫描流量”，不把 404 当坏链 |
| `--top` 大于 URL 总数 | 有多少列多少，不报错 |
| 路径含竖线或尖括号 | Markdown 表格转义、HTML 转义，避免表格错列/XSS |
| 输出目录不可写 | 明确报错，退出 5，不留半份文件 |

### 5.2 init.sh（约 120 行）

流程：依赖检查 → 建目录 → 处理 `.env` → 预创建日志文件 → 可选样例/ cron。

| 动作 | 第二次执行 | 实现 |
|---|---|---|
| 建目录 | 无变化 | `install -d -m 0775 data/logs out conf` |
| 生成 `.env` | 打印“已存在，跳过”，不改内容 | `[[ -f .env ]]` 判断；`--force` 才备份后重建 |
| 创建日志占位 | 不动已有文件 | 日志文件不存在时才 `install -m 0666 /dev/null access.log` |
| 装 cron | 检测标记行，不重复插 | 先 `crontab -l`，再 grep `# logops-managed` 标记 |
| 选端口 | 不重选，打印当前值 | 只在生成 `.env` 时用 `ss` 探测 8080–8090 |

**权限是 nginx 容器化最容易翻车的地方**，init 里要专门处理：

- 镜像里 nginx 以 UID 101 运行，绑定挂载的 `data/logs` 默认属主是宿主机用户，101 写不进去，容器会报 `open() "/var/log/nginx/access.log" failed (13: Permission denied)` 然后退出；
- 课程环境不该要求 sudo，所以 init 预创建 `access.log`、`error.log` 并给 `0666`（文件已存在且可写，nginx 以追加方式打开即可），目录给 `0775`；
- 报告里把 0666 作为“演示环境的取舍”写清楚：日志含 IP/UA，生产应改为 `chown 101:101` + `0640`。

`.env` 生成：

- `WEB_PORT`：`ss -ltn` 探测，8080 起找空闲端口，写入；
- `MYSQL_PASSWORD`、`MYSQL_ROOT_PASSWORD`：`openssl rand -hex 16`，没有 openssl 时用 `od -An -N16 -tx1 /dev/urandom`；
- `TZ=Asia/Shanghai`、`TOP_N=10`、阈值等从模板带过来；
- `.env` 权限 `0600`，`.gitignore` 必须包含它。

其他约定：`--help`；未知参数退出 2；`--force` 重建 `.env` 前备份为 `.env.bak.时间戳`；`--install-cron` 才动 crontab，默认只打印安装命令；`--with-sample` 可选把样例拷进 `data/logs/`（默认不拷，避免污染真实统计）。

### 5.3 镜像与 nginx 配置（M3）

#### 基础镜像选择

| 镜像 | 体积（约） | 非 root | 结论 |
|---|---:|---|---|
| `nginx:1.27`（Debian） | 190 MB | 否，master 为 root | 不选 |
| `nginx:1.27-alpine` | 48 MB | 否，需 root 绑 80/chown | 不选 |
| `nginxinc/nginx-unprivileged:1.27-alpine` | 50 MB | **是，UID 101，监听 8080，pid/temp 在 /tmp** | **选它** |
| `python:3.12-slim` | 130 MB | 可配 | 只有引入上游应用时才考虑 |

选 unprivileged 的理由：开箱即用满足“非 root 运行”，不用在 Dockerfile 里改端口、改 pid 路径、chown 一堆目录；`docker compose exec web whoami` 直接是 `nginx`。代价是必须自己带 `tzdata`（见下），且配置里不能再写 `user` 指令。

#### Dockerfile 示意

```dockerfile
# syntax=docker/dockerfile:1
FROM nginxinc/nginx-unprivileged:1.27-alpine

USER root
RUN apk add --no-cache tzdata \
 && cp /usr/share/zoneinfo/Asia/Shanghai /etc/localtime \
 && echo "Asia/Shanghai" > /etc/timezone

COPY conf/nginx.conf   /etc/nginx/nginx.conf
COPY conf/default.conf /etc/nginx/conf.d/default.conf
COPY site/             /usr/share/nginx/html/
RUN mkdir -p /usr/share/nginx/html/report \
 && chown -R 101:101 /usr/share/nginx/html

USER 101
ENV TZ=Asia/Shanghai
EXPOSE 8080

HEALTHCHECK --interval=10s --timeout=3s --retries=3 \
  CMD wget -q -O /dev/null http://127.0.0.1:8080/healthz || exit 1
```

`tzdata` 不是可选项：Alpine 基础镜像没有 zoneinfo，只设 `TZ` 而不装 tzdata，musl 会回退到 UTC，报告的高峰时段整体偏 8 小时。这是最值得写进报告第 5 节的真实坑之一。

镜像里 `COPY` 一份配置作为兜底，`compose.yml` 又用 bind mount 覆盖同一路径，满足 M4 的“挂载 conf”要求。两处内容必须同源：现场改 `conf/` 后执行 `nginx -t` + `nginx -s reload`（或 `docker compose restart web`）即可生效，不必重建镜像；改完要记得把镜像内那份也同步，避免离线纯镜像运行时行为不一致。

#### nginx.conf 要点

```nginx
worker_processes auto;
pid /tmp/nginx.pid;
error_log /var/log/nginx/error.log warn;

events { worker_connections 1024; }

http {
  include /etc/nginx/mime.types;
  default_type application/octet-stream;

  # 替换官方 nginx.conf 后必须自己指到可写目录，否则 101 写 /var/cache/nginx 会失败
  client_body_temp_path /tmp/client_temp;
  proxy_temp_path       /tmp/proxy_temp;
  fastcgi_temp_path     /tmp/fastcgi_temp;
  uwsgi_temp_path       /tmp/uwsgi_temp;
  scgi_temp_path        /tmp/scgi_temp;

  log_format logops '$remote_addr - $remote_user [$time_local] "$request" '
                    '$status $body_bytes_sent "$http_referer" "$http_user_agent" '
                    '$request_time';
  access_log /var/log/nginx/access.log logops;

  sendfile on;
  keepalive_timeout 65;
  server_tokens off;
  gzip on;
  gzip_types text/css application/javascript application/json image/svg+xml;

  include /etc/nginx/conf.d/*.conf;
}
```

`default.conf` 要点：

- `listen 8080;`（非 root 不能绑 80）；
- `location = /healthz { access_log off; default_type text/plain; return 200 "ok\n"; }`；
- `location = /old-index.html { return 302 /; }`；
- 静态资源 `expires 7d;`，让浏览器第二次访问产生 304；
- `try_files $uri $uri/ =404;` + `error_page 404 /404.html;`；
- 不要写 `user nginx;`（非 root 下无意义，会告警）。

关于 `access_log`：官方 nginx 镜像把 `/var/log/nginx/access.log` 做成指向 `/dev/stdout` 的软链。我们**挂载整个目录** `./data/logs:/var/log/nginx`，软链被目录覆盖，日志才会落成真实文件；如果只挂单个文件，行为会很怪。同时配置里显式写 `access_log` 路径，不依赖镜像默认值。

#### 选做①“多阶段构建”怎么做才不牵强

最终镜像已经约 50 MB，“压到 100 MB 以内”天然达成。如果老师要求字面上的多阶段，可以做一个**有实际产出**的 builder 阶段：

```dockerfile
FROM alpine:3.20 AS builder
RUN apk add --no-cache gzip
COPY site/ /src/
RUN find /src -type f \( -name '*.html' -o -name '*.css' -o -name '*.js' \) \
      -exec gzip -9 -k {} \; \
 && printf '{"built":"%s"}\n' "$(date -u +%FT%TZ)" > /src/build-info.json

FROM nginxinc/nginx-unprivileged:1.27-alpine
# ... 同上，COPY --from=builder /src/ /usr/share/nginx/html/
```

报告里给出三行体积对比（`nginx:1.27`、`nginx:1.27-alpine`、最终镜像），比“为了多阶段而多阶段”更能得分。

### 5.4 compose.yml（M4）

```yaml
name: logops
services:
  web:
    build: { context: ., dockerfile: Dockerfile }
    image: logops-web:1.0
    env_file: .env
    ports: ["${WEB_PORT:?WEB_PORT 未设置}:8080"]
    volumes:
      - ./data/logs:/var/log/nginx
      - ./out:/usr/share/nginx/html/report:ro
      - ./conf/nginx.conf:/etc/nginx/nginx.conf:ro
      - ./conf/default.conf:/etc/nginx/conf.d/default.conf:ro
    healthcheck:
      test: ["CMD", "wget", "-q", "-O", "/dev/null", "http://127.0.0.1:8080/healthz"]
      interval: 10s
      timeout: 3s
      retries: 3
      start_period: 5s
    restart: unless-stopped
    logging:
      driver: json-file
      options: { max-size: "10m", max-file: "3" }
    networks: [frontend]

  db:
    image: mysql:8.0
    profiles: ["db"]
    environment:
      MYSQL_ROOT_PASSWORD: ${MYSQL_ROOT_PASSWORD:?}
      MYSQL_DATABASE: logops
      MYSQL_PASSWORD: ${MYSQL_PASSWORD:?}
    volumes: [dbdata:/var/lib/mysql]
    networks: [frontend]

volumes:
  dbdata:

networks:
  frontend:
```

| 决策 | 选择 | 理由 | 代价 |
|---|---|---|---|
| 端口 | 只发布 `${WEB_PORT}:8080` | 满足“仅暴露必要一个”；8080 避开宿主机 80 冲突 | 非 80，演示要说清地址 |
| 日志卷 | 目录绑定 `./data/logs` | 容器删了日志还在；`docker inspect Mounts` 可证明 | 权限问题要在 init 处理 |
| 配置卷 | `./conf/*.conf` 只读挂到 `/etc/nginx/` | 满足 M4“挂载 data/logs 与 conf”；现场改配置不用重建镜像 | 挂载覆盖镜像内配置，改完必须 reload/restart |
| 报告卷 | `./out` 只读挂到 `/report/` | 分析结果不用重建镜像即可展示 | out 为空时 `/report/` 404 |
| 健康检查 | `/healthz` + 10s 间隔 | 服务真的能响应，不只是进程在 | 检查本身必须关日志 |
| 日志上限 | json-file 10m × 3 | 防止 docker 日志撑爆磁盘 | 与访问日志是两份，报告要说明 |
| db | `profiles: ["db"]` | 默认不启动，选做③才开 | 需要文档说明怎么开 |
| 重启 | `unless-stopped` | 主机重启后自动恢复，满足“服务可托管” | 调试时需手动 stop |

不使用 `container_name`（避免固定名字妨碍重建），不使用 `depends_on`（它只保证启动顺序，不保证就绪；本项目 web 不依赖 db）。如果加 V2 上游，健康检查要看 nginx 自己对上游的探测，不能只看 200。

因为 conf 是挂载进去的，`docker compose up -d` 不会因为文件内容变化而重建容器。`deploy.sh` 在 up 之后补一步：`docker compose exec -T web nginx -t && docker compose exec -T web nginx -s reload`，确保改过的配置真的生效；`nginx -t` 失败就退出 1，不要“看起来起来了”。

### 5.5 check.sh（M5，约 150 行）

| 检查 | 方法 | 默认阈值 | 失败动作 |
|---|---|---|---|
| 根分区磁盘 | `df -P /` 取第 5 列 | >80% | CRIT |
| 仓库所在分区 | `df -P "$ROOT"`（可能与 / 不同） | >80% | CRIT |
| 内存 | `free` 计算 `(Total-Available)/Total` | >90% | CRIT |
| web 容器 | `docker compose ps -q web` + `.State.Health.Status` | 必须 running/healthy | CRIT |
| 端口监听 | `ss -ltn` 查 `${WEB_PORT}` | 必须存在 | CRIT |
| 日志可写 | `[[ -w data/logs/access.log ]]` | 必须可写 | WARN |
| 日志新鲜度 | `find access.log -mmin +N` | 可选，默认关 | WARN |
| 报告新鲜度 | `find out/report.md -mmin +1560` | 可选，默认关 | WARN |

输出格式统一、可 grep：

```text
2026-12-20T07:40:12+08:00 level=CRIT check=disk value=83 threshold=80 msg="根分区使用率 83%，超过 80%"
2026-12-20T07:40:12+08:00 level=CRIT check=container value=missing threshold=running msg="web 容器未运行"
```

- 告警追加到 `out/alert.log`，同时打印到 stdout；`--json` 输出 JSON Lines；
- 同一指标 30 分钟内不重复写（`out/.alert_state` 记录时间戳），避免 cron 每 5 分钟刷屏；`--no-cooldown` 可关；
- 有任一 CRIT 就 `exit 1`，全通过 `exit 0`，用法错误 `exit 2`；
- `--quiet` 只输出告警行，给 cron 用；`--allow-absent` 允许“尚未部署”不报错（首次 init 前自检用）；
- 为什么放 `out/` 而不是 `data/logs/`：避免 `analyze.sh` 把 `alert.log` 当访问日志扫进去，也避免污染 nginx 日志目录。

cron 模板（`conf/logops.cron`，由 `init.sh --install-cron` 渲染绝对路径）：

```cron
PATH=/usr/local/bin:/usr/bin:/bin
SHELL=/bin/bash
MAILTO=""
# logops-managed: do not edit manually
*/5 * * * * cd /opt/logops && /usr/bin/flock -n /tmp/logops-check.lock /opt/logops/check.sh --quiet >> /opt/logops/out/cron.log 2>&1
10 7 * * * cd /opt/logops && /usr/bin/flock -n /tmp/logops-analyze.lock /opt/logops/analyze.sh --log /opt/logops/data/logs/access.log --top 10 --out /opt/logops/out >> /opt/logops/out/cron.log 2>&1
```

`flock` 防止上一轮没跑完又起一轮；`PATH` 显式声明解决“cron 里找不到 docker”的经典问题。

### 5.6 deploy.sh（M5，约 180 行）

```text
预检：.env 存在？docker 可用？端口空闲或属于本项目？磁盘 >1 GB？compose config 通过？
  ↓
构建：docker compose build（--no-build 可跳过；离线场景配合 install.sh）
  ↓
启动：docker compose up -d --remove-orphans
  ↓
配置：docker compose exec -T web nginx -t && nginx -s reload（挂载的 conf 改动生效；失败退出 1）
  ↓
等待：轮询 docker inspect 的 Health.Status，最长 120 秒
  ↓
冒烟：curl /healthz、/、/report/（报告不存在则提示）
  ↓
报告：日志有效行 >0 或 --demo 时执行 analyze.sh
  ↓
输出：访问地址、报告路径、常用命令
失败：打印 compose logs 尾部 → down（不带 -v）→ exit 1
```

等待健康的核心逻辑（兼容没有 `--wait` 的 Compose v2）：

```bash
for _ in $(seq 1 60); do
  cid=$(docker compose ps -q web)
  [[ -n $cid ]] || { sleep 2; continue; }
  st=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$cid")
  [[ $st == healthy ]] && return 0
  [[ $st == exited || $st == dead ]] && return 1
  sleep 2
done
return 1
```

参数与语义：

| 参数 | 作用 |
|---|---|
| `--no-build` | 跳过构建，直接用已加载镜像（离线机器） |
| `--demo` | 启动后生成约 300 条演示流量再分析，保证报告非空 |
| `--keep` | 失败时不 `down`，保留现场给老师排查 |
| `--timeout N` | 健康等待秒数，默认 120 |

“失败即回滚”的边界要说清楚：M5 要求的是**服务回到部署前状态**，最简实现是 `down`（不删卷）并退出非 0；镜像级回滚（保留上一版 `:previous` 标签再切回）属于选做，不要把主线做复杂。`down` 绝对不带 `-v`，否则数据库卷会被删——这是答辩必问点。

空日志的处理：默认部署后如果 `access.log` 为 0 行，**跳过 analyze 但不算失败**，打印“暂无访问，可运行 `tools/loadgen.sh` 或下次加 `--demo`”。现场演示统一用 `./deploy.sh --demo`，避免第③步打开报告是空的。

### 5.7 install.sh 与 Makefile（M6 / 选做⑤）

离线链路：

```bash
make save                     # docker save logops-web:1.0 | gzip > dist/logops-web-1.0.tar.gz
                              # sha256sum 写入 dist/logops-web-1.0.tar.gz.sha256
./install.sh --tar dist/logops-web-1.0.tar.gz --sha256 dist/logops-web-1.0.tar.gz.sha256
```

`install.sh` 做四件事：校验 sha256（不匹配立即退出 1）→ `docker load` → `docker compose up -d --no-build` → 等 healthy 并打印地址。`--verify-only` 只校验不导入；`--force` 允许覆盖同名镜像。

Makefile 四个目标（制表符缩进，别用空格）：

```makefile
.PHONY: build up check report test lint save
build:  ; docker compose build
up:     ; ./deploy.sh
check:  ; ./check.sh
report: ; ./analyze.sh --log data/logs/access.log --top 10 --out out
test:   ; bash tests/run.sh
lint:   ; shellcheck -x init.sh analyze.sh check.sh deploy.sh install.sh lib/*.sh
save:   ; mkdir -p dist && docker save logops-web:1.0 | gzip > dist/logops-web-1.0.tar.gz && sha256sum dist/logops-web-1.0.tar.gz > dist/logops-web-1.0.tar.gz.sha256
```

---

## 6. 契约（12.05 冻结，之后改字段要全员同步）

### 6.1 `.env` 键

| 键 | 默认 | 谁读 | 说明 |
|---|---|---|---|
| `WEB_PORT` | 8080 | compose、deploy、check、init | 宿主机端口，必须来自 `.env` |
| `TZ` | Asia/Shanghai | compose、nginx | 决定日志时区 |
| `TOP_N` | 10 | analyze | TOP 表行数 |
| `DISK_THRESHOLD` | 80 | check | 百分比整数 |
| `MEM_THRESHOLD` | 90 | check | 百分比整数 |
| `LOG_FILE` | data/logs/access.log | check、cron 模板 | 相对仓库根；analyze 仍要求显式 `--log` |
| `OUT_DIR` | out | 全部 | 报告目录 |
| `ALERT_COOLDOWN` | 1800 | check | 秒 |
| `RETENTION_DAYS` | 7 | 轮转脚本（选做） | 天 |
| `MYSQL_ROOT_PASSWORD` | 随机 | db | 仅 `--profile db` 使用 |
| `MYSQL_PASSWORD` | 随机 | db | 仅 `--profile db` 使用 |

规则：`.env.example` 只放占位符；`.env` 不入库、权限 600；脚本用 `${WEB_PORT:?}` 强制存在，不写 `8080` 兜底；compose 用 `${WEB_PORT:?...}`。

### 6.2 产物 schema

- `out/report.md`：8 段固定顺序（见 5.1.5）；
- `out/summary.csv`：`metric,value`，带 BOM，键名固定（见 5.1.5 示例）；
- `out/top_urls.csv`：`rank,url,hits,share_pct,unique_ips`；
- `out/status.csv`：`status,count,share_pct`；
- `out/hourly.csv`：`hour,requests`；
- `out/index.html`：看板，fetch 上面四个 CSV；
- `out/alert.log`：`时间 level=... check=... value=... threshold=... msg="..."`；
- `out/.facts.tsv`：8 列事实表，隐藏文件，可随时删。

### 6.3 CLI 与退出码

| 脚本 | 必填参数 | 退出 0 | 退出 1 | 退出 2 | 其他 |
|---|---|---|---|---|---|
| init.sh | 无 | 初始化完成 | 依赖缺失/写失败 | 未知参数 | — |
| analyze.sh | `--log` | 报告生成 | 运行时错误 | 用法错误 | 3 输入、4 格式、5 输出 |
| check.sh | 无 | 全部通过 | 有 CRIT | 用法错误 | — |
| deploy.sh | 无 | 部署成功且健康 | 构建/启动/健康失败 | 用法错误 | — |
| install.sh | `--tar` | 导入并健康 | 校验/导入失败 | 用法错误 | — |

所有脚本：`--help` 退出 0；参数缺失/未知退出 2；错误信息写 stderr；进度信息写 stdout；`--quiet` 只留错误。

### 6.4 路径与命名

- 脚本内一律用 `ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)` 定位仓库，再 `cd "$ROOT"`；不写死 `/home/xxx`；
- 配置里的路径相对仓库根，cron 里渲染成绝对路径；
- 容器内路径固定：站点 `/usr/share/nginx/html`、日志 `/var/log/nginx`、报告 `/usr/share/nginx/html/report`；
- 镜像 tag 固定 `logops-web:1.0`，离线包文件名与 tag 对应。

### 6.5 变更流程

改契约 = 改接口：先在群里发一条“字段/行为变更”，同步改 README、样例日志、黄金输出、报告口径，再提交。12.18 冻结后只修 bug 不加字段。

---

## 7. 关键取舍（答辩“三个取舍”的底稿）

| 取舍 | 选择 | 理由 | 代价/怎么答 |
|---|---|---|---|
| 静态 nginx vs 反代 + 上游 | 静态单容器 | 满足 M3/M4；日志可控；10 分钟可复现；非 root 简单 | “真实站点可加 upstream，日志加 `$upstream_response_time`，健康检查要探上游” |
| 一个 analyze 还是拆多个脚本 | 一个入口、内部四段 | 验收只认一个命令；内部函数可读、可测 | “拆成 parse/agg/render 三个脚本会增加参数传递和失败点，课程规模不值” |
| 直接扫原日志 vs 事实表 | 单遍 awk + `.facts.tsv` | 只解析一次、可复核、内存有界、支持 `.gz` | “多几 MB 磁盘；10 万行约 6 MB，可接受” |
| nginx 官方镜像 vs unprivileged | unprivileged alpine | 开箱非 root、8080、/tmp 可写 | “要多装 tzdata；版本要 pin，升级时核对 temp 路径” |
| 报告放镜像还是挂载 | `out/` 只读挂载 | 分析后刷新即可见，不重建镜像 | “out 为空时 /report/ 404，部署脚本要提示” |
| 阈值 80/90 | 磁盘 80、内存 90 | 留出写日志与报告的空间；内存按 Available 算，避免 cache 误报 | “阈值来自 `.env`，可按机器调整；告警有 30 分钟冷却” |

补充一个值得主动讲的点：**为什么不用 Python/pandas**。题目约束是 bash + docker，且答辩要能逐行解释；awk 处理 10 万行约 1 秒，依赖为零，老师随机抽一行也能讲清楚。用 Python 反而增加镜像、依赖和“这是不是自己写的”的质疑。

---

## 8. 测试与验收

### 8.1 14 项验收对照

| # | 验收项 | 我们的证据 | 现场命令 |
|---|---|---|---|
| 1 | 仓库可 clone | 目录树、README 三条命令 | `git log --oneline -5`、`tree -L 2` |
| 2 | init 幂等 | 第二次输出“已存在，跳过” | `./init.sh; ./init.sh` |
| 3 | 缺依赖提示 | 无 docker 环境跑 init，退出 1 | `docker run --rm -v "$PWD:/w:ro" ubuntu:22.04 bash /w/init.sh` |
| 4 | analyze 参数 | 缺参 usage + exit 2 | `./analyze.sh; echo $?` |
| 5 | 指标正确 | 现场抽 3 个指标手工核对 | 见 8.2 |
| 6 | 报表完整 | report 8 段、CSV Excel 可开 | `head -40 out/report.md` |
| 7 | 镜像可用 | `docker images`、curl 首页 | `docker images logops-web` |
| 8 | 非 root | `whoami` 为 nginx/101 | `docker compose exec web whoami` |
| 9 | 健康检查 | `ps` 显示 healthy | `docker compose ps` |
| 10 | 数据持久化 | 重启后日志与报告仍在 | `docker compose restart; ls data/logs out` |
| 11 | 巡检告警 | 停容器后 exit 1 + alert.log | `docker stop $(docker compose ps -q web); ./check.sh; echo $?` |
| 12 | 一键部署 | 从零到可访问 ≤10 分钟 | `time ./deploy.sh --demo` |
| 13 | 讲清取舍 | 第 7 节六个取舍 | 口述 |
| 14 | 组员应答 | 每人讲自己文件 + Q&A 卡 | 口述 |

### 8.2 指标核对（现场抽查用）

| 指标 | 手工命令 | 期望 |
|---|---|---|
| 总请求 | `wc -l < 日志` | 与 `total_requests` 一致（干净日志） |
| 独立 IP | `awk '{print $1}' 日志 \| sort -u \| wc -l` | 与 `unique_ips` 一致 |
| TOP1 URL | `awk '{print $7}' 日志 \| sed 's/?.*//' \| sort \| uniq -c \| sort -rn \| head -1` | 与 `top_url`/`top_url_hits` 一致 |
| 某状态码 | `awk '$9==404' 日志 \| wc -l` | 与 `status.csv` 的 404 行一致 |
| 峰值小时 | `awk -F'[][]' '{split($2,a,":"); print a[2]}' 日志 \| sort \| uniq -c \| sort -rn \| head -1` | 与 `peak_hour` 一致 |
| 5xx 总数 | `awk '$9 ~ /^5/' 日志 \| wc -l` | 与 `status_5xx` 一致 |

先声明：含 `"-"` 请求行的日志，`$7/$9` 手工命令会错位，所以脚本用引号解析；现场挑一份干净日志核对，再用畸形样本展示“脚本比手工准”。

### 8.3 夹具与黄金输出

`tests/fixtures/tiny.log` 共 20 行：12 行手工构造 + 8 行从工作区 `access.log` 抽样，覆盖：

- 正常 200、304、302、404、500；
- 请求行 `"-"`、UA 含空格（验证 `$NF` 与整行解析）、query 参数、末尾缺 `request_time`；
- 从 `access.log` 抽的 TLS ClientHello（`\x16\x03...`）、SMB/RDP 探测、absolute-form 代理请求、无 UA 扫描；
- 一条空行、一条截断行；
- 同一天两个小时的分布，便于核对峰值。

`tests/expected/summary.csv` 是人工逐项核对过的期望值；`tests/run.sh` 跑 analyze 后只比较**整数计数与 top_url**，百分比按 2 位小数比较。这样“误差为 0”不是口号，而是 CI/本地可重复的断言。

整份 `access.log` 作为回归用例单独跑一遍，期望值与 [docs/access-baseline.md](docs/access-baseline.md) 一致：总数 6,837、invalid 247、200 890、404 5,654、峰值 05 点 1,127、5xx 0、RT `n/a`。整数必须完全相等，百分比允许 ±0.01。

再补一个 `.gz` 用例：`gzip -c tiny.log > tiny.log.gz`，同一份期望值必须通过，证明输入层解压透明。

### 8.4 故障演练（至少三次，留记录）

| 演练 | 操作 | 期望 | 记录 |
|---|---|---|---|
| 容器挂了 | `docker stop $(docker compose ps -q web)` | `check.sh` 退出 1，alert.log 有 container 行 | 截图 + 时间 |
| 磁盘告警 | `DISK_THRESHOLD=1 ./check.sh` | 退出 1，alert.log 有 disk 行 | 截图 |
| 日志格式错 | 把样例改成 JSON 行喂给 analyze | 退出 4，提示格式不匹配 | 终端输出 |
| 端口占用 | 先起一个 `python -m http.server 8080`，再 init | init 选 8081 或明确报错 | .env 内容 |
| 空日志 | 清空 access.log 后 deploy | 跳过 analyze，服务仍 healthy | 输出 |

### 8.5 静态检查

提交前 `shellcheck -x` 全绿；重点：

- 变量一律加引号（SC2086）；
- `source .env` 前加 `# shellcheck disable=SC1091`；
- `set -euo pipefail` 下，`grep` 无匹配会退出 1，所有“允许无匹配”的地方写 `|| true`；
- `local` 只用于函数内；
- 命令替换失败要能被 `set -e` 捕获，不要 `|| true` 掩盖真实错误。

---

## 9. 风险与踩坑清单（nginx 场景）

| # | 现象 | 根因 | 处理 | 写进报告第 5 节？ |
|---|---|---|---|---|
| 1 | 容器反复重启，日志 `Permission denied` | 绑定目录属主是宿主机用户，容器 UID 101 写不了 | init 预创建 0666 日志文件；或 `chown 101:101` | **是（首选）** |
| 2 | 报告高峰在凌晨 2 点，人工看是上午 10 点 | 容器 UTC，日志 `+0000` | 装 tzdata + `TZ=Asia/Shanghai` + 校验 `date` | **是（首选）** |
| 3 | 总请求数正好多一倍 | http 级和 server 级各写一次 `access_log` | 只保留一处；用 `wc -l` 对比 | 可选 |
| 4 | 每天多 8640 条请求 | healthcheck 每 10 秒打一次 `/healthz` | `access_log off;` | 可选 |
| 5 | 手工 `$9` 与脚本不一致 | 请求行 `"-"` 时字段整体前移；UA 空格让按空白计数不可靠 | 按双引号切分解析 | 可选（很好的加分点） |
| 6 | `set -e` 下脚本莫名退出 | `grep -c` 无匹配返回 1、`wc` 管道失败 | 允许空结果处改用 `if ! grep ...; then :; fi`，或临时关闭 errexit | 可选 |
| 7 | 首次部署后 analyze 报错 | 日志 0 行，除零/空文件 | 空日志退出 3；deploy 跳过并提示 | 可选 |
| 8 | `compose down -v` 后数据没了 | `-v` 删命名卷 | 部署脚本永不使用 `-v`；文档标红 | 答辩必问 |
| 9 | cron 不执行 | PATH 精简、工作目录是 `$HOME` | 绝对路径 + `cd` + 显式 PATH + 重定向 | 可选 |
| 10 | 8080 被占，起不来 | 课程虚拟机常有人先跑别的服务 | init 探测 8080–8090；`.env` 可改 | 可选 |
| 11 | Excel 打开 CSV 中文乱码 | 无 BOM | 写 UTF-8 BOM | 可选 |
| 12 | 日志轮转后磁盘不降 | nginx 持着旧 fd，`rm` 不等于释放 | `copytruncate` 或 `nginx -s reopen`（容器内 USR1） | 选做②再写 |
| 13 | 离线机器 build 失败 | `apk add` 需要网络 | 预构建 tar + `install.sh` + `--no-build` | 可选 |
| 14 | `whoami` 报 “cannot find name” | 用宿主机 UID 覆盖了镜像用户 | 不要覆盖 `user:`，直接用镜像的 101 | 可选 |
| 15 | 改了 `conf/` 却不生效 | compose 不会因 bind mount 内容变化重建容器 | `up` 后执行 `nginx -t` + `nginx -s reload`，或 `restart web` | 可选 |

报告第 5 节只需要写 2 个，建议选 **#1 权限** 和 **#2 时区**：都是 nginx 容器化特有、有明确现象—定位—修复链条、能留下截图证据。第 5 条（引号解析）可以放在第 3 节脚本设计里讲，作为“为什么不用 `$9`”的伏笔。

---

## 10. 分工与排期

| 人 | 主责文件 | 时间窗口 | 前置依赖 | 交付 |
|---|---|---|---|---|
| C | `analyze.sh`、`lib/common.sh`（与 E 共管）、看板模板 | 12.06–12.08 | E 的样例日志 | 六类指标 + 三参数；样例核对基线 |
| D | `Dockerfile`、`compose.yml`、`conf/nginx.conf`、`conf/default.conf`、`install.sh` | 12.09–12.12 | C 的产物 schema | 非 root、healthy、离线包 + sha256 |
| E | `tools/gen_log.sh`、`init.sh`、`check.sh`、`conf/logops.cron`、README | 12.04–12.05 样例；12.12–12.13 脚本 | D 的 compose | 10 万行样例；init 幂等；check 告警 |
| A | `deploy.sh`、演示流程与讲稿 | 12.13–12.15 | C/D/E 的脚本 | 一键部署 15 号跑通；六步演示 |
| B | PPT 10 页、装机卡、离线迁移、答辩串词 | 12.16–12.17 | 各人截图 | PPT、双 U 盘、备份机 |

关键路径与缓冲：

- **12.05 契约冻结**（日志格式、`.env`、CSV、退出码），晚一天全组等；
- 12.08 analyze 必须能在样例上出报告，否则 D 的镜像没有“分析”可演示；
- 12.13 deploy 首次全链路，失败还有 2 天修；
- 12.18 冻结代码/PPT/报告，之后只改错；
- 12.19 断网彩排，录屏；
- 12.20 上午 7:40–8:20 装机复检，装不上换备份机，不在现场排查。

工作量估算（人时）：analyze 12、镜像/编排 9、init/check 7、deploy 5、install/Makefile 4、site 4、样例/工具 5、测试 3、文档/PPT 12，合计约 60 人时，5 人 4 周足够，但前提是契约不再变。

---

## 11. 文档、PPT 与答辩

### 11.1 README 结构（老师会照着做）

1. 一句话说明 + 架构图；
2. 前置条件（Ubuntu 22.04、Docker 24、Compose v2、端口 8080）；
3. **三条命令**：`git clone` → `./init.sh` → `./deploy.sh --demo`；
4. 打开 `http://localhost:8080/` 与 `/report/`；
5. 日常命令：`analyze.sh`、`check.sh`、`make`、cron 安装；
6. 目录说明与数据落点（哪个卷、哪个文件）；
7. 配置项表（`.env`）；
8. 常见问题（端口冲突、权限、时区、离线）；
9. 验收对照表（14 项）；
10. 分工表。

### 11.2 报告 8 节写什么、谁供素材

| 节 | 内容 | 素材来源 | 主笔 |
|---|---|---|---|
| 1 需求与范围 | 解决什么问题；明确不做通用监控平台、实时采集、多租户、TLS | 第 0/1.2 节 | E |
| 2 总体设计 | 组件图、数据流、为什么单容器 | 第 3 节 | E |
| 3 脚本设计 | 每个脚本 CLI/流程/异常/关键片段 | 第 5 节 + 代码 | C（analyze）、E（init/check）、A（deploy） |
| 4 容器与编排 | 基础镜像、分层、非 root、卷、健康检查、日志上限 | 第 5.3/5.4 节 | D |
| 5 关键问题 | 2 个真实踩坑：现象—定位—修复—证据 | 第 9 节 #1/#2 | 当事人 |
| 6 测试与验收 | 14 项结果 + 截图 + 指标核对 | 第 8 节 | E |
| 7 分工与贡献 | 角色、工作量、互评 | 第 10 节 + git log | E |
| 8 不足与改进 | 单机、无 TLS、日志明文、告警单一、看板静态 | 全员 | E |

### 11.3 PPT 10 页

1. 题目与痛点（两小时手工 → 一条命令）
2. 目标与四条验收
3. 架构图（nginx → 日志 → 分析 → 报告）
4. 数据流与日志格式
5. 脚本地图（5 个脚本 + 公共库）
6. 容器与编排（非 root、卷、健康检查）
7. 现场演示六步（截图）
8. 两个踩坑（权限、时区）
9. 三个取舍
10. 分工与 Q&A 备份

演示 8 分钟内不切 PPT；PPT 是讲解背景，不是演示主线。

### 11.4 Q&A 12 问（每题一句要点）

| # | 问题 | 要点 |
|---|---|---|
| 1 | init 第二次为什么不会覆盖 `.env`？哪一行保证？ | `[[ -f .env ]]` 分支直接跳过；`--force` 才备份重建 |
| 2 | `grep` 没匹配时脚本会怎样？ | `set -e` 下会退出；允许空结果的地方用 `if ! grep ...` 显式判断 |
| 3 | 日志是 `.gz` 的，analyze 要改哪里？ | 只改输入层 `stream()`，解析/聚合不动；已有夹具覆盖 |
| 4 | 为什么选这个基础镜像？换 alpine 有什么问题？ | unprivileged 开箱非 root、8080、/tmp；普通 alpine 要 root 绑 80、改 pid/chown |
| 5 | 容器里 `whoami` 是谁？怎么保证？ | `nginx`/101；镜像 `USER 101`，不覆盖 `user:` |
| 6 | healthcheck 检查什么？为什么用 wget？ | `/healthz` 返回 200；alpine 只有 busybox wget，没装 curl |
| 7 | `depends_on` 能保证 db 就绪吗？ | 不能，只保证启动顺序；本项目不依赖 db，V2 要自己探上游 |
| 8 | `down` 与 `down -v` 差在哪？ | 后者删命名卷；部署脚本永不使用 `-v` |
| 9 | cron 为什么要绝对路径？日志写哪？ | PATH 精简、cwd 是 `$HOME`；绝对路径 + `cd` + 重定向到 `out/cron.log` |
| 10 | 这个模块谁写的？解释这段逻辑 | 每人只答自己的文件；Git blame 可查 |
| 11 | Git 里为什么有一次 revert？ | 讲真实事故：契约变更导致样例/脚本不一致，回滚后先改契约 |
| 12 | 三个取舍是什么？ | 静态单容器、一个 analyze 四段、unprivileged 镜像，见第 7 节 |

### 11.5 现场六步（A 的提词卡）

| 步 | 命令 | 预期 | 时间 |
|---|---|---|---|
| 1 | `git log --oneline -5; tree -L 2` | 结构清晰、提交分散 | 40s |
| 2 | `./init.sh; ./init.sh` | 第二次“已存在，跳过” | 50s |
| 3 | `./analyze.sh --log data/logs/access.log --top 10 --out out` | 打开 report.md/CSV，抽 1 个指标核对 | 90s |
| 4 | `./deploy.sh --demo` | 等 healthy，浏览器打开首页与 `/report/` | 150s |
| 5 | `docker stop $(docker compose ps -q web); ./check.sh; echo $?` | 退出 1，`tail out/alert.log` | 60s |
| 6 | `docker inspect -f '{{json .Mounts}}' $(docker compose ps -q web)` | 看到 logs/out/conf 三类挂载 | 40s |

第 4 步若现场网络慢，提前 `docker compose build` 并 `docker save` 备份；`--demo` 的 300 条流量约 10 秒。

---

## 12. 接下来三件事（12.04–12.05）

1. **E：样例日志先行**
   `tools/gen_log.sh --days 7 --requests 100000 --seed 42 --out data/samples/web.log.gz`，同时给出“总请求/独立 IP/TOP1/5xx/峰值小时”五个基线数字。
   完成标准：C 拿到就能跑，gzip 后 <3 MB，两次生成 md5 相同。

2. **C：analyze 的 CLI 与解析器**
   先定 `--log/--top/--out` 与退出码，再写引号切分解析，跑通样例出 `summary.csv`；黄金夹具可以后补。
   完成标准：`./analyze.sh --log data/samples/web.log.gz --top 10 --out out` 一条命令出报告；缺参退出 2。

3. **D：非 root 镜像与权限/时区验证**
   用 `nginx-unprivileged:1.27-alpine` 起一个最小容器，验证三件事：101 能写绑定目录的日志、`date` 是 CST、日志行尾是 `+0800`。
   完成标准：`docker compose exec web whoami` 为 nginx；`data/logs/access.log` 有真实请求；`/healthz` 不出现在日志里。

三件事在 12.05 晚碰一次，任何一件没完成，12.06 的排期就要调整——不要带着“应该能跑”进入下一窗口。

---

## 附录：参考资料

- GNU Bash Reference Manual：https://www.gnu.org/software/bash/manual/
- Docker Documentation：https://docs.docker.com/
- nginx `ngx_http_log_module`：https://nginx.org/en/docs/http/ngx_http_log_module.html
- nginx-unprivileged 镜像说明：https://github.com/nginxinc/docker-nginx-unprivileged
- ShellCheck：https://www.shellcheck.net/
- Compose 规范（healthcheck / profiles / depends_on）：https://docs.docker.com/compose/compose-file/
