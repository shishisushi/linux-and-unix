# Linux & Unix 课程设计

本仓库是《Unix 与 Linux 系统》课程设计：**logops —— 一键交付的 nginx 日志分析服务**。

## 项目

```bash
git clone https://github.com/shishisushi/linux-and-unix.git
cd linux-and-unix/logops
chmod +x ./*.sh tools/*.sh
./init.sh
./deploy.sh --demo
```

> 若已经站在仓库根目录（能看到本 `README.md`），第二条换成 `cd logops` 即可。

- 站点：http://127.0.0.1:8080/
- 看板：http://127.0.0.1:8080/report/
- 报告：`logops/out/report.md`

## 文档

- [设计方案](logops-设计方案.md)
- [完成总结](logops-完成总结.md)
- [真实日志基线](docs/access-baseline.md)
- [项目 README](logops/README.md)
- [宝塔接入](logops/docs/bt-panel.md)

## 说明

- 真实样例日志在 `logops/data/samples/access.log`（6,837 行，来自宝塔后的站点）。
- 仓库不包含 `.env`、运行时日志、报告产物与课程作业原文件。
- 详细验收步骤见 [`logops/README.md`](logops/README.md)。

## 分工

| 姓名 | 学号 | 角色 | 负责内容 |
|---|---|---|---|
| 邹宇昂 | 202421130039 | 戊：仓库基础与展示 | 仓库初始搭建（目录结构、五个脚本与容器配置骨架）、首版服务跑通与提交；答辩现场演示与环境操作 |
| 刘亦凡 | 202421030003 | 甲：环境与实机 | 课程云主机环境踩点；镜像重建与首轮全链路演练；cron 实际触发验证；`check.sh` 维护 |
| 李春 | 202421060111 | 乙：分析链与脚本质量 | `analyze.sh` 指标核对与退出码矩阵；十万行日志压测；ShellCheck 告警清零；实验记录归档 |
| 叶子丹 | 202421060418 | 丙：容器与证据归集 | `Dockerfile` 与 `compose.yml` 维护；容器证据截图（`docs/evidence/`）；日志轮转 |
| 李阳灵 | 202421090109 | 丁：文档与统稿 | 根 README 与 `logops/README` 的命令修正；分工表；课程设计报告第 1、2、6、7、8 节的撰写与全文统稿；成员提交的组织与 `main` 分支的推进；报告、架构图与截图的打包交接 |

> 成员与仓库账号的对应：戊 邹宇昂（`shishisushi`，首版提交 `b1db982`）、乙 李春（`llcc-95`）、丙 叶子丹（`leavesred`）、丁 李阳灵（`Cyal7`）；甲 刘亦凡 的产出以云主机环境核查与实机演练截图为主，仓库内不改脚本。
