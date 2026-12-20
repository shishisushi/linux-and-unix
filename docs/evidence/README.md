# 证据图索引

报告里的现场截图均来自实机执行，按报告图号对照。原图由叶子丹提供，已从任务报告 docx 中解包入库。

| 文件 | 报告图号 | 内容 |
|---|---|---|
| `E2-日志轮转验证.png` | 图2 | check.sh 五项判定全 OK、退出码 0 后清理 8 天前的 `old.log`，保留 `new.log` |
| `E1-容器运行证据.png` | 图3 | `docker images` 显示 74.2 MB（内容 21.1 MB）、`whoami` 返回 nginx、`compose ps` 为 healthy、`inspect` 列出四条绑定挂载 |
| `E3-UID101权限.png` | 图4 | 容器内 `id` 为 uid=101(nginx)；644 的 `locked.log` 追加被拒（Permission denied），改为 666 后写入成功 |
| `E4-RT为nA.png` | 图5 | 样例日志行末无 `$request_time`；analyze.sh 输出总请求 6837、独立 IP 1、5xx 0；`avg_rt_ms` 与 `p95_rt_ms` 均为 n/a |

报告正文见 `docs/report/《Unix与Linux系统》课程设计报告.docx`，图2 对应第 3.4 节，图3 对应第 4.7 节，图4 对应第 5.1 节，图5 对应第 5.3 节。
