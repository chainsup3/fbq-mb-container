# FileBrowser Quantum + MicroBin 合体镜像（复用 tools-sandbox.sh）
# 对外只开一个端口（默认 8080，可用环境变量 PORT 改）：
#   (nginx)  /      -> FileBrowser Quantum (127.0.0.1:8081)
#   /mb/   -> MicroBin            (127.0.0.1:8090)
# 持久数据全部放在 /data（建议挂持久卷）
FROM debian:12-slim

ARG TARGETARCH=amd64
ARG FBQ_VERSION=2.0.1-stable
ARG MB_VERSION=2.1.4

RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends ca-certificates curl tar gzip util-linux procps tini nginx-light; \
    rm -f /etc/nginx/sites-enabled/default; \
    rm -rf /var/lib/apt/lists/*; \
    case "$TARGETARCH" in amd64) A1=amd64; A2=x86_64 ;; arm64) A1=arm64; A2=aarch64 ;; *) echo "unsupported $TARGETARCH"; exit 1 ;; esac; \
    mkdir -p /opt/tools-sandbox/bin /opt/tools-sandbox/tmp; \
    curl -fsSL -o /opt/tools-sandbox/bin/filebrowser "https://github.com/gtsteffaniak/filebrowser/releases/download/v${FBQ_VERSION}/linux-${A1}-filebrowser"; \
    chmod 755 /opt/tools-sandbox/bin/filebrowser; echo "${FBQ_VERSION}" > /opt/tools-sandbox/bin/.fbq.version; \
    curl -fsSL "https://github.com/szabodanika/microbin/releases/download/v${MB_VERSION}/microbin-v${MB_VERSION}-${A2}-unknown-linux-musl.tar.gz" | tar xz -C /tmp; \
    install -m 755 "$(find /tmp -type f -name microbin | head -1)" /opt/tools-sandbox/bin/microbin; \
    echo "${MB_VERSION}" > /opt/tools-sandbox/bin/.mb.version; \
    rm -rf /tmp/*; nginx -v

COPY tools-sandbox.sh /usr/local/bin/tools-sandbox
COPY nginx.conf.tpl /etc/nginx/nginx.conf.tpl
COPY entrypoint.sh /entrypoint.sh
RUN chmod 755 /usr/local/bin/tools-sandbox /entrypoint.sh

ENV PORT=8080 TS_MODE=supervisor
EXPOSE 8080
VOLUME ["/data"]
ENTRYPOINT ["/usr/bin/tini", "--", "/entrypoint.sh"]
