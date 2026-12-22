# syntax=docker/dockerfile:1
FROM nginx:alpine

USER root

# Alpine has no zoneinfo; without tzdata, TZ=Asia/Shanghai silently falls back to UTC.
RUN apk add --no-cache tzdata \
 && cp /usr/share/zoneinfo/Asia/Shanghai /etc/localtime \
 && echo "Asia/Shanghai" > /etc/timezone

COPY conf/nginx.conf   /etc/nginx/nginx.conf
COPY conf/default.conf /etc/nginx/conf.d/default.conf

RUN mkdir -p /usr/share/nginx/html/report \
 && rm -f /usr/share/nginx/html/index.html /usr/share/nginx/html/50x.html \
 && chown -R 101:101 /usr/share/nginx/html

USER 101
ENV TZ=Asia/Shanghai
EXPOSE 8080

HEALTHCHECK --interval=10s --timeout=3s --retries=3 --start-period=5s \
  CMD wget -q -O /dev/null http://127.0.0.1:8080/healthz || exit 1

LABEL org.opencontainers.image.title="logops-web" \
      org.opencontainers.image.description="Course site + nginx access log source for logops"
