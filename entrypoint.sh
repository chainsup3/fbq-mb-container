#!/usr/bin/env bash
# 环境变量：
#   PUBLIC_URL        平台给的公网地址，如 https://xxx.dcdeploy.cloud（不带结尾 /），用于分享链接
#   TS_FBQ_PASSWORD   FBQ 管理员密码（首次启动生效，≥12 位；不填则随机生成并打印到日志）
#   TS_MB_PASSWORD    MicroBin 管理员密码（同上）
#   TS_MB_MAX_MB      MicroBin 附件上限 MB（默认 50）
#   PORT              对外端口（默认 8080）
set -u
D=/data
mkdir -p "$D/etc" "$D/lib" "$D/files" "$D/backups"
link() { # link 目标 链接路径
  if [ -d "$2" ] && [ ! -L "$2" ]; then cp -a "$2/." "$1/" 2>/dev/null || true; rm -rf "$2"; fi
  ln -sfn "$1" "$2"
}
link "$D/etc"     /etc/tools-sandbox
link "$D/lib"     /var/lib/tools-sandbox
link "$D/backups" /var/backups/tools-sandbox
touch "$D/credentials.txt"; chmod 600 "$D/credentials.txt"
ln -sfn "$D/credentials.txt" /root/tools-sandbox-credentials.txt

PUBLIC_URL="${PUBLIC_URL%/}"
args=(install -y --force --run-as root --bind 127.0.0.1 --root "$D/files" --trust-proxy)
[ -n "$PUBLIC_URL" ] && args+=(--fbq-url "$PUBLIC_URL")
tools-sandbox "${args[@]}" || echo "[entrypoint] tools-sandbox install 返回非 0，继续启动 nginx，可看上面的日志"

# MicroBin 挂在 /mb 下：链接前缀必须带 /mb
MB_ENV=/etc/tools-sandbox/microbin.env
if [ -f "$MB_ENV" ]; then
  sed -i '/^MICROBIN_PUBLIC_PATH=/d' "$MB_ENV"
  if [ -n "$PUBLIC_URL" ]; then
    echo "MICROBIN_PUBLIC_PATH=${PUBLIC_URL}/mb" >> "$MB_ENV"
  else
    echo "MICROBIN_PUBLIC_PATH=/mb" >> "$MB_ENV"
  fi
  tools-sandbox restart microbin || true
fi

echo "================ 登录凭据（仅首次生成时有内容）================"
cat "$D/credentials.txt" 2>/dev/null || true
echo "================================================================"
sed "s/__PORT__/${PORT:-8080}/" /etc/nginx/nginx.conf.tpl > /etc/nginx/nginx.conf
nginx -t || exit 1
exec nginx -g "daemon off;"
