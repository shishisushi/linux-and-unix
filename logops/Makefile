SHELL := /bin/bash
LOG_FILE ?= data/logs/access.log
TOP_N ?= 10
OUT_DIR ?= out

.PHONY: help build up down check report sample test lint save install logs ps clean

help:
	@printf '%s\n' \
	  'make build    构建 web 镜像' \
	  'make up       一键部署（./deploy.sh）' \
	  'make check    巡检（./check.sh）' \
	  'make report   分析 LOG_FILE，输出到 OUT_DIR' \
	  'make sample   分析真实样例 data/samples/access.log' \
	  'make test     黄金测试' \
	  'make lint     shellcheck' \
	  'make save     导出离线镜像 tar.gz + sha256' \
	  'make down     停止服务（不删卷）'

build:
	docker compose build

up:
	./deploy.sh

down:
	docker compose down

check:
	./check.sh

report:
	./analyze.sh --log "$(LOG_FILE)" --top "$(TOP_N)" --out "$(OUT_DIR)"

sample:
	./analyze.sh --log data/samples/access.log --top "$(TOP_N)" --out "$(OUT_DIR)"

test:
	bash tests/run.sh

lint:
	shellcheck -x init.sh analyze.sh check.sh deploy.sh install.sh lib/*.sh tools/*.sh tests/*.sh

save:
	mkdir -p dist
	docker save logops-web:1.0 | gzip > dist/logops-web-1.0.tar.gz
	sha256sum dist/logops-web-1.0.tar.gz > dist/logops-web-1.0.tar.gz.sha256

install:
	./install.sh --tar dist/logops-web-1.0.tar.gz --sha256 dist/logops-web-1.0.tar.gz.sha256

logs:
	docker compose logs --tail=100 -f web

ps:
	docker compose ps

clean:
	rm -rf out/* out/.facts.tsv
