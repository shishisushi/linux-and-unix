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
