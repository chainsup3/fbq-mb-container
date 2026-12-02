#!/usr/bin/env bash
# =============================================================================
# tools-sandbox.sh  —  沙盒版一键脚本：FileBrowser Quantum + MicroBin
#                      （另含独立模块：cloudflared 隧道、Tailscale）
#
# 适用：Ubuntu 22.04–26.04 / Debian 12–13，x86_64 与 aarch64；
#       无 systemd 的容器式沙盒（内置守护进程）与有 systemd 的系统（自动改用 systemd）。
#
# 用法：  bash tools-sandbox.sh                 交互菜单
#         bash tools-sandbox.sh <命令> [目标] [选项]
#
# 命令：  install     安装 / 更新（幂等；已有配置与数据会被保留）
#         reinstall   重新安装：强制重新下载程序、重写服务与配置，保留数据
#         redeploy    重新部署：先备份，再清空配置与应用数据，全新部署（不动文件目录）
#         repair      修复：自检并修复 程序/用户/权限/配置/残留进程/自启 等
#         status      查看状态          start|stop|restart [fbq|microbin|all]
#         passwd      重置管理员密码    logs [fbq|microbin] [-f]
#         backup      备份配置与数据    creds   查看已保存的凭据
#         uninstall   卸载（默认保留配置与数据；--purge 全部删除）
#         ensure      保证服务在运行（给自启钩子用）
#
# 选项：  -y/--yes  非交互，全部走默认值/环境变量
#         --only fbq|microbin|both    --fbq-port N    --mb-port N
#         --bind IP（两者监听地址）   --root DIR（文件管理根目录）
#         --run-as USER（默认 tsbox，填 root 则以 root 运行）
#         --admin NAME  --mb-admin NAME  --fbq-url URL（externalUrl）
#         --mb-upload | --mb-no-upload   MicroBin 是否允许上传附件（默认允许）
#         --mb-max-mb N               MicroBin 单个附件大小上限，单位 MB（默认 50）
#         --trust-proxy  --mirror PREFIX（GitHub 下载加速前缀，自备）
#         --reconfigure  --force  --purge  -f/--follow
#
# 环境变量（等价于选项，TS_ 前缀）：
#         TS_FBQ_PASSWORD  TS_MB_PASSWORD    首次安装时使用的管理员密码
#         TS_MB_UPLOAD=1|0 TS_MB_MAX_MB=N    MicroBin 附件开关 / 大小上限（MB）
#         TS_FBQ_VERSION   TS_FBQ_CHANNEL    TS_MB_VERSION   指定版本
#         TS_FBQ_URL       TS_MB_URL         自定义下载地址（完整 URL）
#         TS_MODE=systemd|supervisor         强制选择服务管理方式
#
# ---- 独立模块（与 fbq / microbin 互不影响，可单独使用）----------------------
# cloudflared 隧道：
#         cf install                         只安装 cloudflared（--force 重新下载）
#         cf quick [端口|地址] [--name N]    临时隧道（无需账号，随机 trycloudflare.com 地址）
#         cf token [TOKEN] [--name N]        命名隧道（Cloudflare 后台生成的 token，固定域名）
#         cf api <名称> [端口|地址]           CF_Token=… ROOT_DOMAIN=… 自动建隧道 + DNS（<名称>.<根域名>）+ 映射本地服务
#         cf status | cf url | cf logs [名称] [-f]
#         cf start|stop|restart [名称]       cf remove 名称       cf uninstall
# Tailscale（用户态网络模式，适合没有 TUN 的容器）：
#         tailscale install                  安装并启动 tailscaled（别名 tsn）
#         tailscale up [--auth-key KEY] [--hostname NAME]      登录
#         tailscale serve|funnel <端口|地址> [--https-port 443|8443|10000]
#         tailscale off | status | logs [-f] | logout | start|stop|restart
#         tailscale uninstall [--purge]
# 独立模块选项：--name 名称  --auth-key KEY  --hostname 名称  --https-port N  --protocol http2|quic|auto
# 独立模块环境变量：TS_CF_TOKEN  TS_AUTHKEY  TS_CF_URL  TS_TSN_URL  TS_CF_PROTOCOL
# =============================================================================
set -uo pipefail
umask 022

VERSION="1.1.0"
APP="tools-sandbox"

BASE_DIR="/opt/${APP}"
BIN_DIR="${BASE_DIR}/bin"
LAUNCH_DIR="${BASE_DIR}/run"
TMP_DIR="${BASE_DIR}/tmp"
CONF_DIR="/etc/${APP}"
STATE_DIR="/var/lib/${APP}"
LOG_DIR="/var/log/${APP}"
BACKUP_DIR="/var/backups/${APP}"
SELF_BIN="/usr/local/bin/${APP}"
CRED_FILE="/root/${APP}-credentials.txt"
SETTINGS="${CONF_DIR}/settings.env"
FBQ_CFG="${CONF_DIR}/fbq.yaml"
FBQ_SIG="${CONF_DIR}/fbq.sig"
FBQ_SECRETS="${CONF_DIR}/fbq.secrets.env"
FBQ_BOOT="${CONF_DIR}/fbq.bootstrap"
MB_ENV="${CONF_DIR}/microbin.env"
FBQ_STATE="${STATE_DIR}/fbq"
MB_STATE="${STATE_DIR}/microbin"
FBQ_DB="${FBQ_STATE}/filebrowser.sqlite"
FBQ_BINARY="${BIN_DIR}/filebrowser"
MB_BINARY="${BIN_DIR}/microbin"
PROFILE_HOOK="/etc/profile.d/${APP}.sh"
BASHRC_FILE="/etc/bash.bashrc"
MARK_BEGIN="# >>> ${APP} >>>"
MARK_END="# <<< ${APP} <<<"

SETTING_KEYS="RUN_AS USER_CREATED FBQ_ENABLED FBQ_PORT FBQ_BIND FBQ_ROOT FBQ_ADMIN FBQ_EXTERNAL_URL FBQ_TRUST_PROXY MB_ENABLED MB_PORT MB_BIND MB_ADMIN MB_UPLOAD MB_MAX_MB GH_MIRROR"
OVERRIDE_KEYS="RUN_AS FBQ_ENABLED FBQ_PORT FBQ_BIND FBQ_ROOT FBQ_ADMIN FBQ_EXTERNAL_URL FBQ_TRUST_PROXY MB_ENABLED MB_PORT MB_BIND MB_ADMIN MB_UPLOAD MB_MAX_MB GH_MIRROR FBQ_VERSION FBQ_CHANNEL MB_VERSION FBQ_URL MB_URL FBQ_PASSWORD MB_PASSWORD"

# ------------------------------- 输出与交互 ---------------------------------
if [ -t 1 ]; then
  C_G=$'\033[1;32m'; C_Y=$'\033[1;33m'; C_R=$'\033[1;31m'; C_B=$'\033[1;36m'; C_0=$'\033[0m'
else
  C_G=""; C_Y=""; C_R=""; C_B=""; C_0=""
fi
info() { printf '%s[信息]%s %s\n' "$C_G" "$C_0" "$*"; }
warn() { printf '%s[注意]%s %s\n' "$C_Y" "$C_0" "$*" >&2; }
err()  { printf '%s[错误]%s %s\n' "$C_R" "$C_0" "$*" >&2; }
die()  { err "$*"; exit 1; }
ok()   { printf '  %s✔%s %s\n' "$C_G" "$C_0" "$*"; }
fixed(){ printf '  %s🔧%s %s\n' "$C_Y" "$C_0" "$*"; }
bad()  { printf '  %s✘%s %s\n' "$C_R" "$C_0" "$*"; }
have() { command -v "$1" >/dev/null 2>&1; }

HAVE_TTY=0
ASSUME_YES=0; FORCE=0; PURGE=0; RECONFIGURE=0; FOLLOW=0
detect_tty() { if (exec </dev/tty) 2>/dev/null; then HAVE_TTY=1; fi; }
interactive() { [ "$HAVE_TTY" = 1 ] && [ "$ASSUME_YES" != 1 ]; }

ask() { # ask "提示" "默认值"
  local p="$1" d="${2:-}" a=""
  if interactive; then
    read -r -p "${p}${d:+ [${d}]}: " a </dev/tty || a=""
  fi
  printf '%s' "${a:-$d}"
}
ask_yn() { # ask_yn "提示" y|n  ；非交互时直接返回默认值
  local p="$1" d="${2:-y}" a hint
  interactive || { [ "$d" = y ]; return; }
  [ "$d" = y ] && hint="Y/n" || hint="y/N"
  while :; do
    read -r -p "${p} [${hint}]: " a </dev/tty || a=""
    a="${a:-$d}"
    case "$a" in y|Y|yes|YES) return 0 ;; n|N|no|NO) return 1 ;; esac
  done
}
rand_pass() { od -An -N12 -tx1 /dev/urandom | tr -d ' \n'; }
PASSWORD_RESULT=""
ask_password() { # ask_password "标签"  → PASSWORD_RESULT（空输入=自动生成；至少 12 位）
  local label="$1" p1 p2
  PASSWORD_RESULT=""
  if ! interactive; then PASSWORD_RESULT="$(rand_pass)"; return 0; fi
  while :; do
    read -r -s -p "设置 ${label} 密码（至少 12 位；直接回车=自动生成）: " p1 </dev/tty || p1=""
    printf '\n' >&2
    if [ -z "$p1" ]; then PASSWORD_RESULT="$(rand_pass)"; info "已自动生成强密码（安装结束时会显示并保存）。"; return 0; fi
    if [ "${#p1}" -lt 12 ]; then warn "至少 12 位，请重新输入。"; continue; fi
    read -r -s -p "再次输入确认: " p2 </dev/tty || p2=""
    printf '\n' >&2
    [ "$p1" = "$p2" ] || { warn "两次输入不一致。"; continue; }
    PASSWORD_RESULT="$p1"; return 0
  done
}

# ------------------------------- 设置与校验 ---------------------------------
set_defaults() {
  RUN_AS="tsbox"; USER_CREATED=0
  FBQ_ENABLED=1; FBQ_PORT=8081; FBQ_BIND="0.0.0.0"; FBQ_ROOT="/srv/files"; FBQ_ADMIN="admin"
  FBQ_EXTERNAL_URL=""; FBQ_TRUST_PROXY=0
  MB_ENABLED=1; MB_PORT=8090; MB_BIND="0.0.0.0"; MB_ADMIN="admin"
  MB_UPLOAD=1; MB_MAX_MB=50
  GH_MIRROR=""
  # 版本不写入设置文件：脚本升级后，install 会自动把程序更新到脚本内置的版本。
  FBQ_VERSION="2.0.1"; FBQ_CHANNEL="stable"; MB_VERSION="2.1.4"
  FBQ_PASS=""; MB_PASS=""
}
capture_env_overrides() {
  local k v
  for k in $OVERRIDE_KEYS; do v="TS_${k}"; printf -v "O_${k}" '%s' "${!v:-}"; done
}
apply_overrides() {
  local k v
  for k in $OVERRIDE_KEYS; do
    v="O_${k}"
    [ -n "${!v:-}" ] && printf -v "$k" '%s' "${!v}"
  done
  return 0
}
load_settings() {
  SETTINGS_LOADED=0
  if [ -r "$SETTINGS" ]; then
    # shellcheck disable=SC1090
    . "$SETTINGS" && SETTINGS_LOADED=1
  fi
  return 0
}
init_state() { set_defaults; load_settings; apply_overrides; }
save_settings() {
  local k
  mkdir -p "$CONF_DIR"
  {
    echo "# ${APP} v${VERSION} 设置文件。修改请用：${APP} install --fbq-port 8081 等选项，不要手改。"
    for k in $SETTING_KEYS; do printf '%s=%q\n' "$k" "${!k}"; done
  } | write_atomic "$SETTINGS" 644
}
write_atomic() { # 从 stdin 读内容 → 原子写入 $1，权限 $2
  local f="$1" m="${2:-644}" t
  t="$(mktemp "${f}.XXXXXX")" || return 1
  cat > "$t" && chmod "$m" "$t" && mv -f "$t" "$f"
}
valid_port() { [[ "$1" =~ ^[0-9]+$ ]] && [ "$1" -ge 1 ] && [ "$1" -le 65535 ]; }
valid_bind() { [ "$1" = "::" ] || [[ "$1" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]; }
valid_name() { [[ "$1" =~ ^[A-Za-z0-9_.-]+$ ]]; }
valid_root() {
  [[ "$1" =~ ^/[A-Za-z0-9._/@+-]*$ ]] || return 1
  case "$1" in
    /|/proc|/proc/*|/sys|/sys/*|/dev|/dev/*|/etc|/etc/*|/boot|/boot/*|/usr|/usr/*|/bin|/sbin|/lib|/lib64|/run|/run/*) return 1 ;;
    "$BASE_DIR"|"$BASE_DIR"/*|"$STATE_DIR"|"$STATE_DIR"/*) return 1 ;;
  esac
  return 0
}
validate_settings() {
  valid_name "$RUN_AS" || die "运行用户名不合法：$RUN_AS"
  [[ "$FBQ_ENABLED" =~ ^[01]$ && "$MB_ENABLED" =~ ^[01]$ ]] || die "启用开关只能是 0 或 1。"
  [ "$FBQ_ENABLED$MB_ENABLED" != "00" ] || die "至少启用一个组件。"
  valid_port "$FBQ_PORT" || die "FileBrowser Quantum 端口不合法：$FBQ_PORT"
  valid_port "$MB_PORT" || die "MicroBin 端口不合法：$MB_PORT"
  if [ "$FBQ_ENABLED" = 1 ] && [ "$MB_ENABLED" = 1 ] && [ "$FBQ_PORT" = "$MB_PORT" ]; then
    die "两个组件不能使用同一端口：$FBQ_PORT"
  fi
  valid_bind "$FBQ_BIND" || die "监听地址不合法：$FBQ_BIND（填 0.0.0.0 或 127.0.0.1 等 IPv4，或 ::）"
  valid_bind "$MB_BIND" || die "监听地址不合法：$MB_BIND"
  valid_name "$FBQ_ADMIN" || die "Quantum 管理员用户名只能含字母数字 _ . -"
  valid_name "$MB_ADMIN" || die "MicroBin 管理员用户名只能含字母数字 _ . -"
  [[ "$MB_UPLOAD" =~ ^[01]$ ]] || die "MB_UPLOAD 只能是 0 或 1。"
  [[ "$MB_MAX_MB" =~ ^[0-9]+$ ]] && [ "$MB_MAX_MB" -ge 1 ] && [ "$MB_MAX_MB" -le 102400 ] || die "MicroBin 附件大小上限不合法（1–102400 MB）：$MB_MAX_MB"
  valid_root "$FBQ_ROOT" || die "文件根目录不合法或不安全：$FBQ_ROOT（需绝对路径，仅含 字母数字 . _ / @ + -，且不能是系统目录）"
  [[ "$FBQ_TRUST_PROXY" =~ ^[01]$ ]] || die "FBQ_TRUST_PROXY 只能是 0 或 1。"
  [[ -z "$FBQ_EXTERNAL_URL" || "$FBQ_EXTERNAL_URL" =~ ^https?://[A-Za-z0-9._:/@+-]+$ ]] || die "externalUrl 不合法：$FBQ_EXTERNAL_URL"
  [[ -z "$GH_MIRROR" || "$GH_MIRROR" =~ ^https?://[A-Za-z0-9._:/@+-]+$ ]] || die "镜像前缀不合法：$GH_MIRROR"
}

# ------------------------------- 系统检查 -----------------------------------
OS_PRETTY=""; ARCH="$(uname -m)"; MODE=""; RUN_DIR=""
check_os() {
  [ "$(uname -s)" = Linux ] || die "仅支持 Linux。"
  [ "$(id -u)" -eq 0 ] || die "请以 root 运行（沙盒里通常默认就是 root）。"
  local id="" ver="" major=""
  if [ -r /etc/os-release ]; then
    id="$(. /etc/os-release; printf '%s' "${ID:-}")"
    ver="$(. /etc/os-release; printf '%s' "${VERSION_ID:-}")"
    OS_PRETTY="$(. /etc/os-release; printf '%s' "${PRETTY_NAME:-$id $ver}")"
  fi
  major="${ver%%.*}"
  local supported=0
  case "$id" in
    ubuntu) [[ "$major" =~ ^[0-9]+$ ]] && [ "$major" -ge 22 ] && [ "$major" -le 26 ] && supported=1 ;;
    debian) [[ "$major" =~ ^[0-9]+$ ]] && [ "$major" -ge 12 ] && [ "$major" -le 13 ] && supported=1 ;;
  esac
  if [ "$supported" != 1 ]; then
    warn "当前系统：${OS_PRETTY:-未知}。脚本只在 Ubuntu 22–26 / Debian 12–13 上设计与验证。"
    ask_yn "仍要继续吗？" n || [ "$FORCE" = 1 ] || die "已取消。（可加 --force 跳过此检查）"
  fi
  case "$ARCH" in x86_64|amd64|aarch64|arm64|armv7l|armv7) ;; *) warn "未验证的架构：$ARCH" ;; esac
}
init_rundir() {
  if [ -d /run ] && [ -w /run ]; then RUN_DIR="/run/${APP}"; else RUN_DIR="${STATE_DIR}/run"; fi
  mkdir -p "$RUN_DIR" 2>/dev/null || die "无法创建运行目录：$RUN_DIR"
  chmod 755 "$RUN_DIR"
}
detect_mode() {
  case "${TS_MODE:-}" in systemd|supervisor) MODE="$TS_MODE"; return 0 ;; esac
  if [ -d /run/systemd/system ] && have systemctl && [ "$(cat /proc/1/comm 2>/dev/null)" = systemd ]; then
    MODE="systemd"
  else
    MODE="supervisor"
  fi
}
ensure_deps() {
  local pkgs=()
  have curl || pkgs+=(curl)
  have tar || pkgs+=(tar)
  have gzip || pkgs+=(gzip)
  { have setpriv || have runuser; } || pkgs+=(util-linux)
  [ -s /etc/ssl/certs/ca-certificates.crt ] || pkgs+=(ca-certificates)
  if [ "${#pkgs[@]}" -eq 0 ]; then ok "依赖齐全"; return 0; fi
  have apt-get || die "缺少依赖：${pkgs[*]}，且系统没有 apt-get，请手动安装。"
  info "安装依赖：${pkgs[*]}"
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq >/dev/null 2>&1 || warn "apt-get update 失败，仍尝试安装。"
  apt-get install -y --no-install-recommends "${pkgs[@]}" >/dev/null || die "依赖安装失败：${pkgs[*]}"
  fixed "已安装依赖：${pkgs[*]}"
}

# ------------------------------- 工具函数 -----------------------------------
svc_label() { case "$1" in fbq) echo "FileBrowser Quantum" ;; microbin) echo "MicroBin" ;; esac; }
svc_port()  { case "$1" in fbq) echo "$FBQ_PORT" ;; microbin) echo "$MB_PORT" ;; esac; }
svc_bind()  { case "$1" in fbq) echo "$FBQ_BIND" ;; microbin) echo "$MB_BIND" ;; esac; }
svc_bin()   { case "$1" in fbq) echo "$FBQ_BINARY" ;; microbin) echo "$MB_BINARY" ;; esac; }
svc_enabled() { case "$1" in fbq) [ "$FBQ_ENABLED" = 1 ] ;; microbin) [ "$MB_ENABLED" = 1 ] ;; esac; }
enabled_services() { svc_enabled fbq && echo fbq; svc_enabled microbin && echo microbin; return 0; }
norm_target() {
  case "${1:-}" in
    ""|all) echo all ;;
    fbq|filebrowser|quantum) echo fbq ;;
    microbin|mb) echo microbin ;;
    *) die "未知目标：$1（可用：fbq / microbin / all）" ;;
  esac
}
resolve_targets() { # 输出要操作的服务列表
  local t; t="$(norm_target "${1:-}")" || exit 1
  if [ "$t" = all ]; then enabled_services; else
    svc_enabled "$t" || die "$(svc_label "$t") 未启用。"
    echo "$t"
  fi
}
probe_host() { case "$1" in 0.0.0.0|::|"") echo 127.0.0.1 ;; *) echo "$1" ;; esac; }
port_open() { (exec 3<>"/dev/tcp/$1/$2") 2>/dev/null; }
elf_ok() { [ "$(head -c4 "$1" 2>/dev/null | od -An -tx1 | tr -d ' \n')" = "7f454c46" ]; }
pids_of_bin() { # 列出以指定可执行文件运行的进程
  local bin="$1" d t
  for d in /proc/[0-9]*; do
    t="$(readlink "$d/exe" 2>/dev/null)" || continue
    [ "${t% (deleted)}" = "$bin" ] && echo "${d#/proc/}"
  done
  return 0
}
rotate_log() {
  local f="${LOG_DIR}/$1.log" s
  [ -f "$f" ] || return 0
  s="$(stat -c %s "$f" 2>/dev/null || echo 0)"
  if [ "$s" -gt 10485760 ]; then mv -f "$f" "$f.1"; fi
}
cred_set() {
  local k="$1" v="$2" rest
  [ -f "$CRED_FILE" ] || { : > "$CRED_FILE"; chmod 600 "$CRED_FILE"; }
  rest="$(grep -v "^${k}=" "$CRED_FILE" 2>/dev/null || true)"
  { [ -n "$rest" ] && printf '%s\n' "$rest"; printf '%s=%q\n' "$k" "$v"; } | write_atomic "$CRED_FILE" 600
}
env_get_val() { # env_get_val 文件 KEY → 值（去掉 printf %q 的引号）
  local line; line="$(grep -m1 "^$2=" "$1" 2>/dev/null)" || return 0
  line="${line#*=}"; line="${line#\'}"; line="${line%\'}"; printf '%s' "$line"
}
env_set() { # env_set 文件 KEY VALUE
  local f="$1" k="$2" v="$3"
  { grep -v "^${k}=" "$f" 2>/dev/null; printf '%s=%q\n' "$k" "$v"; } | write_atomic "$f" 600
}
as_runuser() { # 以运行用户身份执行命令
  if [ "$RUN_AS" = root ]; then "$@"; return; fi
  local uid gid
  uid="$(id -u "$RUN_AS")" && gid="$(id -g "$RUN_AS")" || return 1
  if have setpriv; then setpriv --reuid="$uid" --regid="$gid" --init-groups -- "$@"
  else runuser -u "$RUN_AS" -- "$@"; fi
}
fetch() { # fetch URL 输出文件
  local url="$1" out="$2" prog="-sS"
  if [ -n "$GH_MIRROR" ]; then case "$url" in https://github.com/*) url="${GH_MIRROR%/}/${url}" ;; esac; fi
  [ -t 1 ] && prog="--progress-bar"
  curl -fL $prog --retry 3 --retry-delay 2 --connect-timeout 15 --max-time 900 -o "$out" "$url"
}

# ------------------------------ 用户 / 目录 ---------------------------------
ensure_user() {
  [ "$RUN_AS" = root ] && { ok "以 root 运行服务"; return 0; }
  if id "$RUN_AS" >/dev/null 2>&1; then ok "运行用户 ${RUN_AS} 已存在"; return 0; fi
  if have useradd && useradd --system --user-group --no-create-home --home-dir "$STATE_DIR" \
       --shell /usr/sbin/nologin "$RUN_AS" 2>/dev/null; then
    USER_CREATED=1; fixed "已创建运行用户 ${RUN_AS}"
  else
    warn "无法创建用户 ${RUN_AS}，改为以 root 运行。"
    RUN_AS="root"
  fi
}
ensure_dirs() {
  local g
  mkdir -p "$BIN_DIR" "$LAUNCH_DIR" "$TMP_DIR" "$CONF_DIR" "$STATE_DIR" "$LOG_DIR" "$BACKUP_DIR" || die "创建目录失败。"
  chmod 755 "$BASE_DIR" "$BIN_DIR" "$LAUNCH_DIR" "$CONF_DIR" "$STATE_DIR"
  chmod 750 "$LOG_DIR"; chmod 700 "$BACKUP_DIR" "$TMP_DIR"
  g="$(id -gn "$RUN_AS" 2>/dev/null || echo root)"
  if svc_enabled fbq; then
    mkdir -p "$FBQ_STATE/tmp"
    chown -R "${RUN_AS}:${g}" "$FBQ_STATE"; chmod 750 "$FBQ_STATE"
  fi
  if svc_enabled microbin; then
    mkdir -p "$MB_STATE/microbin_data/attachments"
    chown -R "${RUN_AS}:${g}" "$MB_STATE"; chmod 750 "$MB_STATE"
  fi
  ok "目录与权限就绪"
}
ensure_fbq_root() {
  local g; g="$(id -gn "$RUN_AS" 2>/dev/null || echo root)"
  if [ ! -d "$FBQ_ROOT" ]; then
    mkdir -p "$FBQ_ROOT" || die "无法创建文件目录：$FBQ_ROOT"
    [ "$RUN_AS" = root ] || chown "${RUN_AS}:${g}" "$FBQ_ROOT"
    fixed "已创建文件目录 ${FBQ_ROOT}"
  fi
  if as_runuser test -w "$FBQ_ROOT"; then
    ok "文件目录 ${FBQ_ROOT} 可读写"
  else
    warn "运行用户 ${RUN_AS} 对 ${FBQ_ROOT} 没有写权限，Quantum 将无法上传/修改文件。"
    if ask_yn "是否把该目录（递归）的属主改为 ${RUN_AS}？" n; then
      chown -R "${RUN_AS}:${g}" "$FBQ_ROOT" && fixed "已修改属主"
    else
      warn "可手动执行：chown -R ${RUN_AS}:${g} ${FBQ_ROOT}   或安装时加 --run-as root"
    fi
  fi
}

# ------------------------------ 程序下载 ------------------------------------
install_fbq_bin() { # install_fbq_bin [force]
  local force="${1:-0}" arch url tmp out want cur
  want="${FBQ_VERSION}-${FBQ_CHANNEL}"
  cur="$(cat "${BIN_DIR}/.fbq.version" 2>/dev/null || true)"
  if [ "$force" != 1 ] && [ -x "$FBQ_BINARY" ] && elf_ok "$FBQ_BINARY" && [ "$cur" = "$want" ]; then
    ok "FileBrowser Quantum v${want} 已就绪"; return 0
  fi
  case "$ARCH" in
    x86_64|amd64) arch="amd64" ;; aarch64|arm64) arch="arm64" ;; armv7l|armv7) arch="armv7" ;;
    *) err "FileBrowser Quantum 不支持架构：$ARCH"; return 1 ;;
  esac
  url="${O_FBQ_URL:-https://github.com/gtsteffaniak/filebrowser/releases/download/v${want}/linux-${arch}-filebrowser}"
  info "下载 FileBrowser Quantum v${want}（${arch}）..."
  tmp="$(mktemp "${TMP_DIR}/fbq.XXXXXX")"
  if ! fetch "$url" "$tmp"; then
    rm -f "$tmp"
    err "下载失败：$url"
    err "可尝试：--mirror <GitHub加速前缀>，或 TS_FBQ_VERSION=x.y.z / TS_FBQ_URL=完整地址，并到 GitHub Releases 核对文件名。"
    return 1
  fi
  if ! elf_ok "$tmp"; then rm -f "$tmp"; err "下载内容不是 Linux 可执行文件（可能被拦截或链接失效）：$url"; return 1; fi
  chmod 755 "$tmp"
  if out="$(timeout 15 "$tmp" version 2>&1)"; then printf '    %s\n' "$out" | head -3
  else warn "新程序无法正常输出版本（不一定是错误）：$(printf '%s' "$out" | head -1)"; fi
  [ -f "$FBQ_BINARY" ] && cp -a "$FBQ_BINARY" "${FBQ_BINARY}.prev"
  mv -f "$tmp" "$FBQ_BINARY"; chown root:root "$FBQ_BINARY"; chmod 755 "$FBQ_BINARY"
  echo "$want" > "${BIN_DIR}/.fbq.version"
  fixed "已安装 FileBrowser Quantum v${want}"
}
install_mb_bin() { # install_mb_bin [force]
  local force="${1:-0}" arch url tmp tdir bin cur
  cur="$(cat "${BIN_DIR}/.mb.version" 2>/dev/null || true)"
  if [ "$force" != 1 ] && [ -x "$MB_BINARY" ] && elf_ok "$MB_BINARY" && [ "$cur" = "$MB_VERSION" ]; then
    ok "MicroBin v${MB_VERSION} 已就绪"; return 0
  fi
  case "$ARCH" in
    x86_64|amd64) arch="x86_64" ;; aarch64|arm64) arch="aarch64" ;;
    *) err "MicroBin 脚本内置地址不支持架构：$ARCH（可用 TS_MB_URL 指定）"; return 1 ;;
  esac
  url="${O_MB_URL:-https://github.com/szabodanika/microbin/releases/download/v${MB_VERSION}/microbin-v${MB_VERSION}-${arch}-unknown-linux-musl.tar.gz}"
  info "下载 MicroBin v${MB_VERSION}（${arch}）..."
  tmp="$(mktemp "${TMP_DIR}/mb.XXXXXX")"; tdir="$(mktemp -d "${TMP_DIR}/mbx.XXXXXX")"
  if ! fetch "$url" "$tmp"; then
    rm -rf "$tmp" "$tdir"
    err "下载失败：$url"
    err "可尝试：--mirror <GitHub加速前缀>，或 TS_MB_VERSION=x.y.z / TS_MB_URL=完整地址，并到 GitHub Releases 核对文件名。"
    return 1
  fi
  if ! tar -xzf "$tmp" -C "$tdir" 2>/dev/null; then rm -rf "$tmp" "$tdir"; err "解压失败（下载内容不是 tar.gz）。"; return 1; fi
  bin="$(find "$tdir" -type f -name microbin -print -quit)"
  if [ -z "$bin" ] || ! elf_ok "$bin"; then rm -rf "$tmp" "$tdir"; err "压缩包中没有可用的 microbin 可执行文件。"; return 1; fi
  [ -f "$MB_BINARY" ] && cp -a "$MB_BINARY" "${MB_BINARY}.prev"
  install -m 755 -o root -g root "$bin" "${MB_BINARY}.new" && mv -f "${MB_BINARY}.new" "$MB_BINARY"
  rm -rf "$tmp" "$tdir"
  echo "$MB_VERSION" > "${BIN_DIR}/.mb.version"
  fixed "已安装 MicroBin v${MB_VERSION}"
}

# ------------------------------ 配置文件 ------------------------------------
cfg_sig() { printf '%s|%s|%s|%s|%s|%s' "$FBQ_PORT" "$FBQ_BIND" "$FBQ_ROOT" "$FBQ_ADMIN" "$FBQ_EXTERNAL_URL" "$FBQ_TRUST_PROXY"; }
write_fbq_yaml() {
  {
    echo "# 由 ${APP} v${VERSION} 生成。Quantum 对未知键严格校验，手改写错会导致启动失败。"
    echo "# 改端口/目录等请用：${APP} install --fbq-port N --root DIR ...（会自动重写本文件并备份旧文件）"
    echo "http:"
    echo "  port: ${FBQ_PORT}"
    echo "  listen: \"${FBQ_BIND}\""
    [ "$FBQ_TRUST_PROXY" = 1 ] && echo "  trustProxyHeaders: true"
    [ -n "$FBQ_EXTERNAL_URL" ] && echo "  externalUrl: \"${FBQ_EXTERNAL_URL}\""
    echo "server:"
    echo "  database:"
    echo "    path: \"${FBQ_DB}\""
    echo "  cacheDir: \"${FBQ_STATE}/tmp\""
    echo "  sources:"
    echo "    - path: \"${FBQ_ROOT}\""
    echo "      name: \"Files\""
    echo "      config:"
    echo "        defaultEnabled: true"
    echo "auth:"
    echo "  adminUsername: \"${FBQ_ADMIN}\""
    echo "  methods:"
    echo "    password:"
    echo "      enabled: true"
    echo "      minLength: 12"
    echo "      signup: false"
  } | write_atomic "$FBQ_CFG" 644
}
fbq_cfg_valid() {
  [ -s "$FBQ_CFG" ] && grep -q '^http:' "$FBQ_CFG" && grep -q '^server:' "$FBQ_CFG" && grep -q '^auth:' "$FBQ_CFG"
}
need_pass() { # need_pass fbq|mb  → 确保 FBQ_PASS / MB_PASS 有值（环境变量 > 交互输入 > 随机生成）
  local which="$1" var ov label val
  if [ "$which" = fbq ]; then var="FBQ_PASS"; ov="$O_FBQ_PASSWORD"; label="FileBrowser Quantum 管理员(${FBQ_ADMIN})"
  else var="MB_PASS"; ov="$O_MB_PASSWORD"; label="MicroBin 管理员(${MB_ADMIN})"; fi
  val="${!var}"
  if [ -z "$val" ]; then
    if [ -n "$ov" ]; then val="$ov"; else ask_password "$label"; val="$PASSWORD_RESULT"; fi
  fi
  [ "${#val}" -ge 12 ] || die "密码至少 12 位。"
  printf -v "$var" '%s' "$val"
}
ensure_fbq_config() { # ensure_fbq_config [force_rewrite]
  local force="${1:-0}" sig
  if [ ! -s "$FBQ_SECRETS" ]; then
    {
      printf "FILEBROWSER_JWT_TOKEN_SECRET='%s'\n" "$(head -c 32 /dev/urandom | base64 | tr -d '\n')"
      printf "FILEBROWSER_TOTP_SECRET='%s'\n" "$(head -c 32 /dev/urandom | base64 | tr -d '\n')"
    } | write_atomic "$FBQ_SECRETS" 600
    fixed "已生成 JWT/TOTP 密钥（${FBQ_SECRETS}）"
  else ok "密钥文件存在"; chmod 600 "$FBQ_SECRETS"; fi
  sig="$(cfg_sig)"
  if [ "$force" = 1 ] || ! fbq_cfg_valid || [ "$(cat "$FBQ_SIG" 2>/dev/null)" != "$sig" ]; then
    [ -s "$FBQ_CFG" ] && cp -a "$FBQ_CFG" "${FBQ_CFG}.bak.$(date +%Y%m%d%H%M%S)"
    write_fbq_yaml && printf '%s' "$sig" > "$FBQ_SIG"
    fixed "已写入 Quantum 配置 ${FBQ_CFG}"
  else ok "Quantum 配置有效"; fi
  if [ ! -s "$FBQ_DB" ]; then
    need_pass fbq
    printf '%s' "$FBQ_PASS" | write_atomic "$FBQ_BOOT" 600
    NEW_FBQ_DB=1
    fixed "数据库不存在：首次启动将用新管理员密码创建账号"
  else
    rm -f "$FBQ_BOOT"; ok "Quantum 数据库已存在，沿用现有账号"
  fi
}
mb_no_upload_value() { [ "$MB_UPLOAD" = 1 ] && echo false || echo true; }
apply_mb_upload_settings() { # 把附件设置写入已有的 microbin.env
  env_set "$MB_ENV" MICROBIN_NO_FILE_UPLOAD "$(mb_no_upload_value)"
  env_set "$MB_ENV" MICROBIN_MAX_FILE_SIZE_UNENCRYPTED_MB "$MB_MAX_MB"
  env_set "$MB_ENV" MICROBIN_MAX_FILE_SIZE_ENCRYPTED_MB "$MB_MAX_MB"
}
write_mb_env() { # $1 = 管理员密码
  {
    echo "# MicroBin 环境变量。修改后执行：${APP} restart microbin"
    echo "# BIND/PORT 由 ${SETTINGS} 决定，请勿在此处设置。其余变量见 MicroBin 官方文档。"
    printf '%s=%q\n' MICROBIN_ADMIN_USERNAME "$MB_ADMIN"
    printf '%s=%q\n' MICROBIN_ADMIN_PASSWORD "$1"
    printf '%s=%q\n' MICROBIN_GC_DAYS 15
    printf '%s=%q\n' MICROBIN_NO_FILE_UPLOAD "$(mb_no_upload_value)"
    printf '%s=%q\n' MICROBIN_MAX_FILE_SIZE_UNENCRYPTED_MB "$MB_MAX_MB"
    printf '%s=%q\n' MICROBIN_MAX_FILE_SIZE_ENCRYPTED_MB "$MB_MAX_MB"
    printf '%s=%q\n' MICROBIN_FOOTER_TEXT "Temporary paste service; content may expire automatically."
    echo "# 附件开关：MICROBIN_NO_FILE_UPLOAD=false 允许上传，true 禁止；大小上限见上面两项（MB）。"
    echo "# 也可用：${APP} install --mb-upload --mb-max-mb 100 重新应用。"
  } | write_atomic "$MB_ENV" 600
}
ensure_mb_config() {
  if [ ! -s "$MB_ENV" ]; then
    need_pass mb
    write_mb_env "$MB_PASS"; NEW_MB_ENV=1
    fixed "已生成 MicroBin 配置（含管理员密码）：${MB_ENV}"
  else
    chmod 600 "$MB_ENV"
    env_set "$MB_ENV" MICROBIN_ADMIN_USERNAME "$MB_ADMIN"
    if [ -n "$O_MB_UPLOAD$O_MB_MAX_MB" ] || [ "$RECONFIGURE" = 1 ]; then
      apply_mb_upload_settings
      fixed "已更新 MicroBin 附件设置：$([ "$MB_UPLOAD" = 1 ] && echo "允许上传，单个上限 ${MB_MAX_MB} MB" || echo "禁止上传")"
    fi
    ok "MicroBin 配置存在"
  fi
}

# ------------------------------ 启动脚本 / 守护 -----------------------------
launcher_header() { # $1=名称 $2=工作目录
  printf '#!/usr/bin/env bash\n# 由 %s v%s 生成，请勿手改（reinstall / repair 会覆盖）\nset -u\nRUN_AS=%q\nWORKDIR=%q\ncd "$WORKDIR" || exit 1\nexport HOME="$WORKDIR"\n' \
    "$APP" "$VERSION" "$RUN_AS" "$2"
}
launcher_drop() {
  cat <<'EOF'
run_cmd() {
  if [ "$RUN_AS" != root ] && [ "$(id -u)" = 0 ]; then
    uid="$(id -u "$RUN_AS")" || exit 1
    gid="$(id -g "$RUN_AS")" || exit 1
    if command -v setpriv >/dev/null 2>&1; then
      exec setpriv --reuid="$uid" --regid="$gid" --init-groups -- "$@"
    fi
    exec runuser -u "$RUN_AS" -- "$@"
  fi
  exec "$@"
}
EOF
}
write_launchers() {
  if svc_enabled fbq; then
    {
      launcher_header fbq "$FBQ_STATE"
      launcher_drop
      printf 'set -a\n[ -r %q ] && . %q\nset +a\n' "$FBQ_SECRETS" "$FBQ_SECRETS"
      printf 'if [ -s %q ]; then FILEBROWSER_ADMIN_PASSWORD="$(cat %q)"; export FILEBROWSER_ADMIN_PASSWORD; fi\n' "$FBQ_BOOT" "$FBQ_BOOT"
      printf 'run_cmd %q -c %q\n' "$FBQ_BINARY" "$FBQ_CFG"
    } | write_atomic "${LAUNCH_DIR}/fbq.sh" 755
  fi
  if svc_enabled microbin; then
    {
      launcher_header microbin "$MB_STATE"
      launcher_drop
      printf 'set -a\n[ -r %q ] && . %q\nset +a\n' "$MB_ENV" "$MB_ENV"
      printf 'export MICROBIN_BIND=%q MICROBIN_PORT=%q\n' "$MB_BIND" "$MB_PORT"
      printf 'run_cmd %q\n' "$MB_BINARY"
    } | write_atomic "${LAUNCH_DIR}/microbin.sh" 755
  fi
  ok "启动脚本已生成"
}
write_supervisor() {
  local content
  content="$(cat <<'EOF'
#!/usr/bin/env bash
# ts-supervise <name> —— 极简守护进程：服务退出后自动重启（不放弃；失败多了降为每 60 秒重试），并互相拉起看门狗
name="${1:?用法: ts-supervise <name>}"
base="__BASE__"
rundir="${TS_RUN_DIR:-/run/tools-sandbox}"
logdir="${TS_LOG_DIR:-/var/log/tools-sandbox}"
launch="$base/run/$name.sh"
pidfile="$rundir/$name.pid"
log="$logdir/$name.log"
mkdir -p "$rundir" "$logdir"
if [ -r "$pidfile" ]; then
  old="$(cat "$pidfile" 2>/dev/null)"
  if [ -n "$old" ] && [ "$old" != "$$" ] && [ -r "/proc/$old/cmdline" ] \
     && tr '\0' ' ' < "/proc/$old/cmdline" | grep -q ts-supervise; then exit 0; fi
fi
echo $$ > "$pidfile"
child=0
cleanup() {
  if [ "$child" -gt 0 ]; then
    kill -TERM "$child" 2>/dev/null
    for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$child" 2>/dev/null || break; sleep 1; done
    kill -KILL "$child" 2>/dev/null
  fi
  [ "$(cat "$pidfile" 2>/dev/null)" = "$$" ] && rm -f "$pidfile"
  exit 0
}
trap cleanup TERM INT
trap '' HUP
# 尽量不被 OOM 先杀（容器里没有 CAP_SYS_RESOURCE 时会静默失败，不影响运行）
echo -900 > /proc/self/oom_score_adj 2>/dev/null || true
# 看门狗不在就拉起来（看门狗反过来也会拉起本进程：互相兜底，只要有一个活着就能全部恢复）
wd_revive() {
  wp="$(cat "$rundir/watchdog.pid" 2>/dev/null)"
  if [ -n "$wp" ] && [ -r "/proc/$wp/cmdline" ] && tr '\0' ' ' < "/proc/$wp/cmdline" | grep -q ts-watchdog; then return 0; fi
  [ -x "$base/bin/ts-watchdog" ] || return 0
  TS_RUN_DIR="$rundir" TS_LOG_DIR="$logdir" nohup setsid "$base/bin/ts-watchdog" </dev/null >/dev/null 2>&1 &
}
fails=0
while :; do
  t0=$SECONDS
  "$launch" >>"$log" 2>&1 &
  child=$!
  while kill -0 "$child" 2>/dev/null; do
    sleep 30 & wait $!
    wd_revive
  done
  wait "$child"; rc=$?
  child=0
  up=$((SECONDS - t0))
  echo "[$(date '+%F %T')] ts-supervise: $name 退出 rc=$rc，已运行 ${up}s" >>"$log"
  if [ "$up" -ge 60 ]; then fails=0; else fails=$((fails + 1)); fi
  # 不再放弃：连续失败多了就改成每 60 秒重试（磁盘满、端口被占等恢复后会自己起来）
  if [ "$fails" -eq 10 ]; then echo "[$(date '+%F %T')] ts-supervise: 连续失败 10 次，改为每 60 秒重试。请查看日志或执行 repair。" >>"$log"; fi
  delay=$((fails * 3)); [ "$delay" -lt 2 ] && delay=2; [ "$delay" -gt 30 ] && delay=30
  [ "$fails" -ge 10 ] && delay=60
  sleep "$delay" & wait $!
done
[ "$(cat "$pidfile" 2>/dev/null)" = "$$" ] && rm -f "$pidfile"
EOF
)"
  printf '%s\n' "${content//__BASE__/$BASE_DIR}" | write_atomic "${BIN_DIR}/ts-supervise" 755
}
write_ensure() {
  local content svcs n
  svcs="$(for n in $(enabled_services); do [ -x "$(svc_bin "$n")" ] && [ -x "${LAUNCH_DIR}/${n}.sh" ] && echo "$n"; done | tr '\n' ' ')"
  content="$(cat <<'EOF'
#!/bin/sh
# ts-ensure —— 登录/开机钩子：保证已启用的服务在运行（幂等，可重复调用）
RUN="${TS_RUN_DIR:-__RUN__}"
mkdir -p "$RUN" 2>/dev/null
if command -v flock >/dev/null 2>&1; then
  exec 9>"$RUN/ensure.lock"
  flock -n 9 || exit 0
fi
for n in __SVCS__ $(cat "__CONF__/autostart.list" 2>/dev/null); do
  alive=0
  if [ -r "$RUN/$n.pid" ]; then
    p="$(cat "$RUN/$n.pid" 2>/dev/null)"
    if [ -n "$p" ] && [ -r "/proc/$p/cmdline" ] && tr '\0' ' ' < "/proc/$p/cmdline" | grep -q ts-supervise; then alive=1; fi
  fi
  [ "$alive" = 1 ] && continue
  TS_RUN_DIR="$RUN" nohup setsid "__BASE__/bin/ts-supervise" "$n" </dev/null >/dev/null 2>&1 9>&- &
done
wp="$(cat "$RUN/watchdog.pid" 2>/dev/null)"
if [ -n "$wp" ] && [ -r "/proc/$wp/cmdline" ] && tr '\0' ' ' < "/proc/$wp/cmdline" | grep -q ts-watchdog; then :
elif [ -x "__BASE__/bin/ts-watchdog" ]; then
  TS_RUN_DIR="$RUN" nohup setsid "__BASE__/bin/ts-watchdog" </dev/null >/dev/null 2>&1 9>&- &
fi
exit 0
EOF
)"
  content="${content//__RUN__/$RUN_DIR}"; content="${content//__SVCS__/$svcs}"; content="${content//__CONF__/$CONF_DIR}"; content="${content//__BASE__/$BASE_DIR}"
  printf '%s\n' "$content" | write_atomic "${BIN_DIR}/ts-ensure" 755
  write_watchdog
}
write_watchdog() { # ts-watchdog：每 30 秒跑一次 ts-ensure，并检查端口；进程在但端口连续 3 次不通就重启该服务
  local content checks="" n
  for n in $(enabled_services); do checks="${checks}${n}:$(probe_host "$(svc_bind "$n")"):$(svc_port "$n") "; done
  content="$(cat <<'EOF'
#!/usr/bin/env bash
# ts-watchdog —— 常驻看门狗（由 ts-ensure / ts-supervise / cron 互相拉起）
rundir="${TS_RUN_DIR:-__RUN__}"
logdir="${TS_LOG_DIR:-__LOG__}"
pidfile="$rundir/watchdog.pid"
log="$logdir/watchdog.log"
mkdir -p "$rundir" "$logdir"
old="$(cat "$pidfile" 2>/dev/null)"
if [ -n "$old" ] && [ "$old" != "$$" ] && [ -r "/proc/$old/cmdline" ] && tr '\0' ' ' < "/proc/$old/cmdline" | grep -q ts-watchdog; then exit 0; fi
echo $$ > "$pidfile"
echo -900 > /proc/self/oom_score_adj 2>/dev/null || true
trap '[ "$(cat "$pidfile" 2>/dev/null)" = "$$" ] && rm -f "$pidfile"; exit 0' TERM INT
trap '' HUP
declare -A bad
while :; do
  "__BASE__/bin/ts-ensure" >/dev/null 2>&1
  for c in __CHECKS__; do
    n="${c%%:*}"; hp="${c#*:}"; h="${hp%:*}"; p="${hp##*:}"
    sp="$(cat "$rundir/$n.pid" 2>/dev/null)"
    if [ -z "$sp" ] || [ ! -r "/proc/$sp/cmdline" ]; then bad[$n]=0; continue; fi
    if (exec 3<>"/dev/tcp/$h/$p") 2>/dev/null; then bad[$n]=0; continue; fi
    bad[$n]=$(( ${bad[$n]:-0} + 1 ))
    if [ "${bad[$n]}" -ge 3 ]; then
      echo "[$(date '+%F %T')] ts-watchdog: $n 端口 $p 连续 3 次不通，重启服务进程" >>"$log"
      pkill -TERM -P "$sp" 2>/dev/null   # 只杀服务进程，ts-supervise 会马上重新拉起
      bad[$n]=0
    fi
  done
  sleep 30 & wait $!
done
EOF
)"
  content="${content//__RUN__/$RUN_DIR}"; content="${content//__LOG__/$LOG_DIR}"; content="${content//__BASE__/$BASE_DIR}"; content="${content//__CHECKS__/$checks}"
  printf '%s\n' "$content" | write_atomic "${BIN_DIR}/ts-watchdog" 755
}
unit_name() { echo "${APP}-$1.service"; }
write_units() {
  local n
  for n in $(enabled_services); do
    cat > "/etc/systemd/system/$(unit_name "$n").service.tmp" <<EOF
[Unit]
Description=${APP}: $(svc_label "$n")
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=${LAUNCH_DIR}/${n}.sh
Restart=on-failure
RestartSec=5
StandardOutput=append:${LOG_DIR}/${n}.log
StandardError=inherit

[Install]
WantedBy=multi-user.target
EOF
    mv -f "/etc/systemd/system/$(unit_name "$n").service.tmp" "/etc/systemd/system/$(unit_name "$n")"
  done
  systemctl daemon-reload
}
remove_units() {
  local n u
  for n in fbq microbin; do
    u="/etc/systemd/system/$(unit_name "$n")"
    if [ -f "$u" ]; then
      have systemctl && { systemctl disable --now "$(unit_name "$n")" >/dev/null 2>&1 || true; }
      rm -f "$u"
    fi
  done
  have systemctl && systemctl daemon-reload >/dev/null 2>&1 || true
}
add_hooks() {
  printf '%s\n' "# ${APP}: 登录时自动拉起服务（沙盒重启后进程不会自动恢复）" \
    '[ "$(id -u)" = 0 ] && [ -x '"${BIN_DIR}"'/ts-ensure ] && ( '"${BIN_DIR}"'/ts-ensure >/dev/null 2>&1 & )' \
    | write_atomic "$PROFILE_HOOK" 644
  if [ -f "$BASHRC_FILE" ] && ! grep -qF "$MARK_BEGIN" "$BASHRC_FILE"; then
    {
      echo ""; echo "$MARK_BEGIN"
      echo '[ "$(id -u)" = 0 ] && [ -x '"${BIN_DIR}"'/ts-ensure ] && ( '"${BIN_DIR}"'/ts-ensure >/dev/null 2>&1 & )'
      echo "$MARK_END"
    } >> "$BASHRC_FILE"
  fi
  # 有 cron 就再加一层：每分钟跑一次 ts-ensure（不依赖 SSH 登录）
  if have crontab; then
    (crontab -l 2>/dev/null | grep -v "${BIN_DIR}/ts-ensure" || true; echo "* * * * * ${BIN_DIR}/ts-ensure >/dev/null 2>&1") | crontab - 2>/dev/null || true
    if ! pgrep -x cron >/dev/null 2>&1 && ! pgrep -x crond >/dev/null 2>&1; then
      { have cron && cron >/dev/null 2>&1; } || { have crond && crond >/dev/null 2>&1; } || true
    fi
  fi
}
remove_hooks() {
  rm -f "$PROFILE_HOOK"
  if have crontab; then (crontab -l 2>/dev/null | grep -v "${BIN_DIR}/ts-ensure" || true) | crontab - 2>/dev/null || true; fi
  if [ -n "${RUN_DIR:-}" ] && [ -r "${RUN_DIR}/watchdog.pid" ]; then kill -TERM "$(cat "${RUN_DIR}/watchdog.pid")" 2>/dev/null; rm -f "${RUN_DIR}/watchdog.pid"; fi
  if [ -f "$BASHRC_FILE" ] && grep -qF "$MARK_BEGIN" "$BASHRC_FILE"; then
    sed -i "/# >>> ${APP} >>>/,/# <<< ${APP} <<</d" "$BASHRC_FILE"
  fi
}
setup_runtime() { # 生成启动脚本，并按模式配置守护/自启
  write_launchers
  if [ "$MODE" = systemd ]; then
    remove_hooks
    write_units
    local n; for n in $(enabled_services); do systemctl enable "$(unit_name "$n")" >/dev/null 2>&1; done
    ok "已配置 systemd 服务并设为开机自启"
  else
    remove_units
    write_supervisor; write_ensure; add_hooks
    ok "已配置内置守护进程与登录自启钩子（沙盒重启后，SSH 登录一次即自动拉起）"
  fi
}
install_self() {
  local src="${BASH_SOURCE[0]:-$0}"
  if [ -f "$src" ]; then
    if [ "$(readlink -f "$src")" != "$(readlink -f "$SELF_BIN" 2>/dev/null)" ]; then
      install -m 755 "$src" "$SELF_BIN" && ok "管理命令已安装：${APP}（以后直接输入 ${APP} 即可）"
    fi
  else
    warn "脚本不是从文件运行的（管道执行），未安装 ${APP} 管理命令；请先保存为文件再运行：wget -O ${APP}.sh <地址> && bash ${APP}.sh"
  fi
}

# ------------------------------ 服务控制 ------------------------------------
sup_pid() {
  local f="${RUN_DIR}/$1.pid" p
  [ -r "$f" ] || return 1
  p="$(cat "$f" 2>/dev/null)"
  [[ "$p" =~ ^[0-9]+$ ]] || return 1
  [ -r "/proc/$p/cmdline" ] || return 1
  tr '\0' ' ' < "/proc/$p/cmdline" | grep -q ts-supervise || return 1
  echo "$p"
}
svc_running() {
  if [ "$MODE" = systemd ]; then systemctl is-active --quiet "$(unit_name "$1")"; else sup_pid "$1" >/dev/null; fi
}
kill_orphans() { # 结束残留的服务进程（没有守护进程管理的）
  local bin pids i
  bin="$(svc_bin "$1")"; pids="$(pids_of_bin "$bin")"
  [ -n "$pids" ] || return 0
  # shellcheck disable=SC2086
  kill -TERM $pids 2>/dev/null
  for i in 1 2 3 4 5; do pids="$(pids_of_bin "$bin")"; [ -z "$pids" ] && return 0; sleep 1; done
  # shellcheck disable=SC2086
  kill -KILL $pids 2>/dev/null
  return 0
}
svc_stop() {
  local n="$1" p i
  if [ "$MODE" = systemd ]; then
    systemctl stop "$(unit_name "$n")" >/dev/null 2>&1
  elif p="$(sup_pid "$n")"; then
    kill -TERM "$p" 2>/dev/null
    for i in $(seq 1 15); do kill -0 "$p" 2>/dev/null || break; sleep 1; done
    if kill -0 "$p" 2>/dev/null; then kill -KILL -- "-$p" 2>/dev/null; kill -KILL "$p" 2>/dev/null; fi
  fi
  rm -f "${RUN_DIR}/${n}.pid"
  kill_orphans "$n"
  return 0
}
svc_start() {
  local n="$1" i port host
  svc_running "$n" && return 0
  [ -x "$(svc_bin "$n")" ] || { err "$(svc_label "$n") 程序不存在，请先执行 install 或 repair。"; return 1; }
  [ -x "${LAUNCH_DIR}/${n}.sh" ] || { err "启动脚本缺失，请执行 repair。"; return 1; }
  kill_orphans "$n"
  port="$(svc_port "$n")"; host="$(probe_host "$(svc_bind "$n")")"
  if port_open "$host" "$port"; then
    err "端口 ${port} 已被其他程序占用，$(svc_label "$n") 无法启动。可用 --$( [ "$n" = fbq ] && echo fbq || echo mb )-port 换端口。"
    return 1
  fi
  rotate_log "$n"
  if [ "$MODE" = systemd ]; then
    systemctl start "$(unit_name "$n")" || return 1
  else
    rm -f "${RUN_DIR}/${n}.pid"
    if have setsid; then
      TS_RUN_DIR="$RUN_DIR" TS_LOG_DIR="$LOG_DIR" nohup setsid "${BIN_DIR}/ts-supervise" "$n" </dev/null >/dev/null 2>&1 &
    else
      TS_RUN_DIR="$RUN_DIR" TS_LOG_DIR="$LOG_DIR" nohup "${BIN_DIR}/ts-supervise" "$n" </dev/null >/dev/null 2>&1 &
    fi
    disown 2>/dev/null || true
    for i in $(seq 1 30); do sup_pid "$n" >/dev/null && return 0; sleep 0.1; done
    err "守护进程启动失败。"; return 1
  fi
}
wait_listen() { # wait_listen 名称 [秒]
  local n="$1" t="${2:-25}" i host port
  port="$(svc_port "$n")"; host="$(probe_host "$(svc_bind "$n")")"
  for ((i = 0; i < t; i++)); do
    port_open "$host" "$port" && return 0
    sleep 1
  done
  return 1
}
show_log_tail() { [ -f "${LOG_DIR}/$1.log" ] && { echo "---- ${LOG_DIR}/$1.log（最后 15 行）----"; tail -n 15 "${LOG_DIR}/$1.log"; echo "----"; }; }
start_verify() { # start_verify 服务... ；返回失败数
  local n failed=0
  for n in "$@"; do
    svc_stop "$n"
    if svc_start "$n" && wait_listen "$n" 25; then
      ok "$(svc_label "$n") 运行中，端口 $(svc_port "$n") 已监听"
    else
      bad "$(svc_label "$n") 未能正常启动"; show_log_tail "$n"; failed=$((failed + 1))
    fi
  done
  return "$failed"
}

# ------------------------------ 安装流程 ------------------------------------
gather_config() {
  local first=0 choice v
  [ "$SETTINGS_LOADED" = 1 ] || first=1
  if [ "$first" = 1 ] || [ "$RECONFIGURE" = 1 ]; then
    if interactive; then
      echo
      info "配置安装选项（直接回车使用括号内的默认值）"
      if [ -z "$O_FBQ_ENABLED$O_MB_ENABLED" ]; then
        echo "  1) FileBrowser Quantum + MicroBin（默认）"; echo "  2) 仅 FileBrowser Quantum"; echo "  3) 仅 MicroBin"
        choice="$(ask "选择安装内容" 1)"
        case "$choice" in 2) FBQ_ENABLED=1; MB_ENABLED=0 ;; 3) FBQ_ENABLED=0; MB_ENABLED=1 ;; *) FBQ_ENABLED=1; MB_ENABLED=1 ;; esac
      fi
      if [ "$FBQ_ENABLED" = 1 ]; then
        [ -z "$O_FBQ_PORT" ]  && FBQ_PORT="$(ask "Quantum 端口" "$FBQ_PORT")"
        [ -z "$O_FBQ_ROOT" ]  && FBQ_ROOT="$(ask "文件管理根目录" "$FBQ_ROOT")"
        [ -z "$O_FBQ_ADMIN" ] && FBQ_ADMIN="$(ask "Quantum 管理员用户名" "$FBQ_ADMIN")"
      fi
      if [ "$MB_ENABLED" = 1 ]; then
        [ -z "$O_MB_PORT" ]  && MB_PORT="$(ask "MicroBin 端口" "$MB_PORT")"
        [ -z "$O_MB_ADMIN" ] && MB_ADMIN="$(ask "MicroBin 管理员用户名" "$MB_ADMIN")"
        if [ -z "$O_MB_UPLOAD" ]; then
          if ask_yn "MicroBin 是否允许上传附件？" "$([ "$MB_UPLOAD" = 1 ] && echo y || echo n)"; then MB_UPLOAD=1; else MB_UPLOAD=0; fi
        fi
        if [ "$MB_UPLOAD" = 1 ] && [ -z "$O_MB_MAX_MB" ]; then
          MB_MAX_MB="$(ask "附件单个大小上限（MB）" "$MB_MAX_MB")"
        fi
      fi
      if [ -z "$O_FBQ_BIND$O_MB_BIND" ]; then
        v="$(ask "监听地址（0.0.0.0=沙盒端口映射可访问；127.0.0.1=仅本机）" "$FBQ_BIND")"
        FBQ_BIND="$v"; MB_BIND="$v"
      fi
      [ -z "$O_RUN_AS" ] && RUN_AS="$(ask "服务运行用户（root=以 root 运行）" "$RUN_AS")"
    fi
  fi
  validate_settings
  # 端口被其他程序占用时提前报错（本服务自己正在用的旧端口不算冲突）
  local n port old
  for n in $(enabled_services); do
    port="$(svc_port "$n")"
    port_open "$(probe_host "$(svc_bind "$n")")" "$port" || continue
    old="$(saved_port "$n")"
    if [ "$old" = "$port" ] && { svc_running "$n" || [ -n "$(pids_of_bin "$(svc_bin "$n")")" ]; }; then continue; fi
    die "$(svc_label "$n") 的端口 ${port} 已被其他程序占用，请换一个端口（--$( [ "$n" = fbq ] && echo fbq || echo mb )-port N）。"
  done
}
saved_port() { # 设置文件里记录的旧端口
  [ -r "$SETTINGS" ] || return 0
  ( . "$SETTINGS" 2>/dev/null; case "$1" in fbq) echo "${FBQ_PORT:-}" ;; microbin) echo "${MB_PORT:-}" ;; esac )
}
do_install() { # do_install force_download force_cfg
  local force_dl="${1:-0}" force_cfg="${2:-0}" n failed=() rc=0
  NEW_FBQ_DB=0; NEW_MB_ENV=0
  info "系统检查"
  check_os; init_rundir; detect_mode; ensure_deps
  ok "${OS_PRETTY:-未知系统} / ${ARCH} / 服务管理方式：${MODE}"
  gather_config
  save_settings
  info "准备运行环境"
  ensure_user; save_settings; ensure_dirs
  if svc_enabled fbq; then
    info "FileBrowser Quantum"
    if install_fbq_bin "$force_dl"; then ensure_fbq_root; ensure_fbq_config "$force_cfg"; else failed+=(fbq); fi
  fi
  if svc_enabled microbin; then
    info "MicroBin"
    if install_mb_bin "$force_dl"; then ensure_mb_config; else failed+=(microbin); fi
  fi
  info "服务与自启"
  setup_runtime
  install_self
  info "启动服务"
  local to_start=()
  for n in $(enabled_services); do
    case " ${failed[*]:-} " in *" $n "*) ;; *) to_start+=("$n") ;; esac
  done
  if [ "${#to_start[@]}" -gt 0 ]; then start_verify "${to_start[@]}" || rc=$?; fi
  # Quantum 首次启动成功后，立刻销毁一次性初始密码文件，之后在网页里改密码不会被重启覆盖
  if [ -s "$FBQ_BOOT" ] && port_open "$(probe_host "$FBQ_BIND")" "$FBQ_PORT"; then rm -f "$FBQ_BOOT"; fi
  save_credentials
  print_summary
  if [ "${#failed[@]}" -gt 0 ] || [ "$rc" -gt 0 ]; then
    warn "部分组件未成功。排查后可执行：${APP} repair"
    return 1
  fi
  return 0
}
save_credentials() {
  if [ "$NEW_FBQ_DB" = 1 ] && [ -n "$FBQ_PASS" ]; then
    cred_set FILEBROWSER_QUANTUM_ADMIN_USER "$FBQ_ADMIN"; cred_set FILEBROWSER_QUANTUM_ADMIN_PASSWORD "$FBQ_PASS"
  fi
  if [ "$NEW_MB_ENV" = 1 ] && [ -n "$MB_PASS" ]; then
    cred_set MICROBIN_ADMIN_USER "$MB_ADMIN"; cred_set MICROBIN_ADMIN_PASSWORD "$MB_PASS"
  fi
  [ -f "$CRED_FILE" ] && chmod 600 "$CRED_FILE"
  return 0
}
print_summary() {
  echo
  printf '%s================ 完成 ================%s\n' "$C_B" "$C_0"
  if svc_enabled fbq; then
    echo "FileBrowser Quantum   本机 http://127.0.0.1:${FBQ_PORT}/   监听 ${FBQ_BIND}:${FBQ_PORT}"
    echo "  文件目录：${FBQ_ROOT}    运行用户：${RUN_AS}"
    if [ "$NEW_FBQ_DB" = 1 ]; then echo "  管理员：${FBQ_ADMIN}    密码：${FBQ_PASS}"; else echo "  管理员账号沿用已有数据库（忘记密码：${APP} passwd fbq）"; fi
  fi
  if svc_enabled microbin; then
    echo "MicroBin              本机 http://127.0.0.1:${MB_PORT}/   监听 ${MB_BIND}:${MB_PORT}"
    if [ "$NEW_MB_ENV" = 1 ]; then echo "  管理页 /admin  用户：${MB_ADMIN}    密码：${MB_PASS}"; else echo "  管理员沿用已有配置（${MB_ENV}；重置：${APP} passwd microbin）"; fi
    if [ "$(env_get_val "$MB_ENV" MICROBIN_NO_FILE_UPLOAD)" = false ]; then
      echo "  附件：已开启，单个上限 $(env_get_val "$MB_ENV" MICROBIN_MAX_FILE_SIZE_UNENCRYPTED_MB) MB；15 天自动清理（可在 ${MB_ENV} 修改）"
    else
      echo "  附件：未开启（仅文本）；开启：${APP} install --mb-upload [--mb-max-mb N]；15 天自动清理"
    fi
  fi
  echo
  echo "凭据保存在：${CRED_FILE}（仅 root 可读）。首次登录后建议在网页里再改一次密码。"
  echo "下一步：到沙盒控制台的 Network（端口）里添加上面的端口，才能从外部访问；"
  echo "        强烈建议再套一层 HTTPS（平台自带域名/证书，或自备反向代理），不要明文暴露。"
  echo "管理：${APP} status | restart | logs -f | repair | backup | passwd | uninstall"
  printf '%s======================================%s\n' "$C_B" "$C_0"
}

# ------------------------------ 各子命令 ------------------------------------
cmd_install()   { init_state; do_install 0 0; }
cmd_reinstall() {
  init_state
  [ "$SETTINGS_LOADED" = 1 ] || warn "没有找到已有安装，将按全新安装处理。"
  info "重新安装：强制重新下载程序并重写服务/配置；数据与账号保留。"
  do_install 1 1
}
cmd_redeploy() {
  init_state; check_os; init_rundir; detect_mode
  echo "【重新部署】将：停止服务 → 备份 → 清空 配置、密钥、数据库、MicroBin 数据、已保存凭据 → 全新部署。"
  echo "不会删除：文件管理根目录（${FBQ_ROOT}）里的任何文件。"
  if [ "$FORCE" != 1 ]; then
    interactive || die "非交互模式下需加 --force 才会执行重新部署。"
    [ "$(ask "确认请输入 YES" "")" = "YES" ] || die "已取消。"
  fi
  cmd_backup quiet || warn "备份失败，但仍继续（已确认）。"
  local n keep_user="$USER_CREATED"
  for n in fbq microbin; do svc_stop "$n"; done
  rm -rf "$FBQ_STATE" "$MB_STATE"
  rm -f "$FBQ_CFG" "$FBQ_SIG" "$FBQ_SECRETS" "$FBQ_BOOT" "$MB_ENV" "$SETTINGS" "$CRED_FILE" "${FBQ_CFG}".bak.*
  ok "旧配置与数据已清空"
  init_state; USER_CREATED="$keep_user"
  RECONFIGURE=1
  do_install 0 1
}
cmd_repair() {
  init_state
  [ "$SETTINGS_LOADED" = 1 ] || warn "找不到设置文件（${SETTINGS}），将以默认设置修复；如端口/目录不同请带选项重试。"
  NEW_FBQ_DB=0; NEW_MB_ENV=0
  info "【修复】逐项检查并自动修复"
  check_os; init_rundir; detect_mode; ensure_deps
  validate_settings
  ensure_user; ensure_dirs
  local n failed=() to_start=()
  if svc_enabled fbq; then
    if install_fbq_bin 0; then ensure_fbq_root; ensure_fbq_config 0; else failed+=(fbq); fi
  fi
  if svc_enabled microbin; then
    if install_mb_bin 0; then ensure_mb_config; else failed+=(microbin); fi
  fi
  save_settings
  setup_runtime
  install_self
  # 残留进程、过期 pid 文件
  for n in $(enabled_services); do
    if [ "$MODE" = supervisor ] && [ -f "${RUN_DIR}/${n}.pid" ] && ! sup_pid "$n" >/dev/null; then rm -f "${RUN_DIR}/${n}.pid"; fixed "已清理 ${n} 的过期 pid 文件"; fi
    if [ "$MODE" = supervisor ] && ! sup_pid "$n" >/dev/null && [ -n "$(pids_of_bin "$(svc_bin "$n")")" ]; then fixed "发现无人管理的 ${n} 残留进程，已清理"; kill_orphans "$n"; fi
    case " ${failed[*]:-} " in *" $n "*) ;; *) to_start+=("$n") ;; esac
  done
  info "重启并验证服务"
  local rc=0
  if [ "${#to_start[@]}" -gt 0 ]; then start_verify "${to_start[@]}" || rc=$?; fi
  if [ -s "$FBQ_BOOT" ] && port_open "$(probe_host "$FBQ_BIND")" "$FBQ_PORT"; then rm -f "$FBQ_BOOT"; fi
  save_credentials
  if [ "$NEW_FBQ_DB" = 1 ] && [ -n "$FBQ_PASS" ]; then echo "  Quantum 管理员 ${FBQ_ADMIN} 的新密码：${FBQ_PASS}（已保存到 ${CRED_FILE}）"; fi
  if [ "$NEW_MB_ENV" = 1 ] && [ -n "$MB_PASS" ]; then echo "  MicroBin 管理员 ${MB_ADMIN} 的新密码：${MB_PASS}（已保存到 ${CRED_FILE}）"; fi
  echo
  if [ "${#failed[@]}" -eq 0 ] && [ "$rc" -eq 0 ]; then info "修复完成，一切正常。"; return 0; fi
  err "仍有问题：请查看上面的日志片段；网络问题可加 --mirror，或用 redeploy 全新部署。"
  return 1
}
cmd_status() {
  init_state; detect_mode; init_rundir
  local n pid ver os; os="$( . /etc/os-release 2>/dev/null; printf '%s' "${PRETTY_NAME:-?}")"
  printf '%s%s v%s%s   系统：%s / %s   服务管理：%s\n' "$C_B" "$APP" "$VERSION" "$C_0" "$os" "$ARCH" "$MODE"
  [ "$SETTINGS_LOADED" = 1 ] || { warn "尚未安装（找不到 ${SETTINGS}）。执行：bash $0 install"; return 0; }
  for n in fbq microbin; do
    echo
    printf '%s%s%s\n' "$C_B" "$(svc_label "$n")" "$C_0"
    if ! svc_enabled "$n"; then echo "  未启用"; continue; fi
    ver="$(cat "${BIN_DIR}/.$([ "$n" = fbq ] && echo fbq || echo mb).version" 2>/dev/null || echo 未安装)"
    echo "  程序版本：${ver}"
    if svc_running "$n"; then
      pid="$(pids_of_bin "$(svc_bin "$n")" | head -1)"
      ok "运行中（服务进程 pid：${pid:-?}）"
    else bad "未运行（start 启动；repair 修复）"; fi
    if port_open "$(probe_host "$(svc_bind "$n")")" "$(svc_port "$n")"; then ok "端口 $(svc_bind "$n"):$(svc_port "$n") 正在响应"
    else bad "端口 $(svc_bind "$n"):$(svc_port "$n") 无响应"; fi
    echo "  本机地址：http://127.0.0.1:$(svc_port "$n")/"
    [ "$n" = fbq ] && echo "  文件目录：${FBQ_ROOT}（$(du -sh "$FBQ_ROOT" 2>/dev/null | cut -f1 || echo ?)）    运行用户：${RUN_AS}"
    [ "$n" = microbin ] && echo "  数据目录：${MB_STATE}/microbin_data（$(du -sh "$MB_STATE" 2>/dev/null | cut -f1 || echo ?)）"
    echo "  日志：${LOG_DIR}/${n}.log"
  done
  echo
  if [ "$MODE" = supervisor ]; then
    if [ -x "${BIN_DIR}/ts-ensure" ] && [ -f "$PROFILE_HOOK" ]; then ok "自启：登录钩子已就绪（沙盒重启后 SSH 登录一次会自动拉起）"
    else bad "自启钩子缺失，执行 repair"; fi
  else
    local u; for n in $(enabled_services); do
      u="$(systemctl is-enabled "$(unit_name "$n")" 2>/dev/null || echo 未启用)"; echo "  systemd $(unit_name "$n")：${u}"
    done
  fi
}
cmd_start() { init_state; check_os; init_rundir; detect_mode; local t; t="$(resolve_targets "${ARG1:-}")" || return 1; local n rc=0
  for n in $t; do
    if svc_running "$n"; then ok "$(svc_label "$n") 已在运行"; continue; fi
    if svc_start "$n" && wait_listen "$n" 25; then ok "$(svc_label "$n") 已启动"; else bad "$(svc_label "$n") 启动失败"; show_log_tail "$n"; rc=1; fi
  done; return "$rc"; }
cmd_stop() { init_state; check_os; init_rundir; detect_mode; local n t; t="$(resolve_targets "${ARG1:-}")" || return 1; for n in $t; do svc_stop "$n"; ok "$(svc_label "$n") 已停止"; done; }
cmd_restart() { init_state; check_os; init_rundir; detect_mode; local t; t="$(resolve_targets "${ARG1:-}")" || return 1
  # shellcheck disable=SC2086
  start_verify $t; }
cmd_ensure() { init_state; init_rundir; detect_mode
  if [ "$MODE" = systemd ]; then local n; for n in $(enabled_services); do svc_running "$n" || systemctl start "$(unit_name "$n")" >/dev/null 2>&1; done
  else [ -x "${BIN_DIR}/ts-ensure" ] && "${BIN_DIR}/ts-ensure"; fi; }
cmd_logs() { init_state
  local files=() n t
  t="$(resolve_targets "${ARG1:-}")" || return 1
  for n in $t; do [ -f "${LOG_DIR}/${n}.log" ] && files+=("${LOG_DIR}/${n}.log"); done
  [ "${#files[@]}" -gt 0 ] || die "还没有日志。"
  if [ "$FOLLOW" = 1 ]; then tail -n 50 -f "${files[@]}"; else tail -n 100 "${files[@]}"; fi; }
cmd_creds() { [ -f "$CRED_FILE" ] || die "没有已保存的凭据（${CRED_FILE}）。"
  warn "注意：若你在网页里改过密码，这里的记录可能已过期。"; cat "$CRED_FILE"; }
cmd_backup() { # cmd_backup [quiet]
  init_state; check_os; init_rundir; detect_mode
  local f paths=() n was=() out ts; ts="$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$BACKUP_DIR"; chmod 700 "$BACKUP_DIR"
  out="${BACKUP_DIR}/${APP}-${ts}.tar.gz"
  for f in "${CONF_DIR#/}" "${STATE_DIR#/}" "${CRED_FILE#/}"; do [ -e "/$f" ] && paths+=("$f"); done
  [ "${#paths[@]}" -gt 0 ] || { warn "没有可备份的内容。"; return 1; }
  # 为保证 SQLite 数据一致，备份时短暂停服务
  for n in $(enabled_services); do svc_running "$n" && was+=("$n"); done
  for n in "${was[@]:-}"; do [ -n "$n" ] && svc_stop "$n"; done
  tar -czf "$out" -C / --exclude="${STATE_DIR#/}/fbq/tmp" --exclude="${STATE_DIR#/}/run" "${paths[@]}" 2>/dev/null; local rc=$?
  chmod 600 "$out" 2>/dev/null
  for n in "${was[@]:-}"; do [ -n "$n" ] && svc_start "$n"; done
  if [ "$rc" -ne 0 ]; then err "备份失败。"; return 1; fi
  [ "${1:-}" = quiet ] && ok "已备份到 ${out}" || { info "已备份到 ${out}（不含文件管理根目录 ${FBQ_ROOT} 里的文件）"; }
  # 只保留最近 10 份
  ls -1t "${BACKUP_DIR}"/${APP}-*.tar.gz 2>/dev/null | tail -n +11 | xargs -r rm -f
  return 0
}
cmd_passwd() {
  init_state; check_os; init_rundir; detect_mode
  [ "$SETTINGS_LOADED" = 1 ] || die "尚未安装。"
  local t="${ARG1:-}"
  if [ -z "$t" ]; then
    if [ "$FBQ_ENABLED$MB_ENABLED" = "11" ]; then
      interactive || die "请指定目标：passwd fbq 或 passwd microbin"
      t="$(ask "重置哪个的管理员密码？(fbq/microbin)" fbq)"
    else svc_enabled fbq && t=fbq || t=microbin; fi
  fi
  t="$(norm_target "$t")" || exit 1; [ "$t" != all ] || die "请指定 fbq 或 microbin。"
  svc_enabled "$t" || die "$(svc_label "$t") 未启用。"
  local pass
  if [ -n "${O_FBQ_PASSWORD}${O_MB_PASSWORD}" ]; then
    pass="$([ "$t" = fbq ] && echo "$O_FBQ_PASSWORD" || echo "$O_MB_PASSWORD")"
    [ "${#pass}" -ge 12 ] || die "密码至少 12 位。"
  else ask_password "$(svc_label "$t") 管理员"; pass="$PASSWORD_RESULT"; fi
  if [ "$t" = fbq ]; then
    svc_stop fbq
    if printf '%s\n' "$pass" | ( cd "$FBQ_STATE" && as_runuser "$FBQ_BINARY" user set "$FBQ_ADMIN" --password -a -c "$FBQ_CFG" ); then
      cred_set FILEBROWSER_QUANTUM_ADMIN_USER "$FBQ_ADMIN"; cred_set FILEBROWSER_QUANTUM_ADMIN_PASSWORD "$pass"
      ok "已重置 Quantum 管理员 ${FBQ_ADMIN} 的密码（该账号的 2FA 也会被清除）"
    else
      err "官方 CLI 重置失败（该版本命令可能不同）。可在网页里改密码，或用 ${APP} redeploy 全新部署。"
    fi
    start_verify fbq >/dev/null
  else
    env_set "$MB_ENV" MICROBIN_ADMIN_PASSWORD "$pass"
    cred_set MICROBIN_ADMIN_USER "$MB_ADMIN"; cred_set MICROBIN_ADMIN_PASSWORD "$pass"
    start_verify microbin >/dev/null
    ok "已重置 MicroBin 管理员密码"
  fi
  [ -n "${O_FBQ_PASSWORD}${O_MB_PASSWORD}" ] || echo "新密码：${pass}"
}
cmd_uninstall() {
  init_state; init_rundir; detect_mode
  [ "$(id -u)" -eq 0 ] || die "请以 root 运行。"
  echo "【卸载】将停止服务，并移除：服务/自启钩子、程序文件（${BASE_DIR}）、${APP} 管理命令。"
  echo "默认保留：配置与数据（${CONF_DIR}、${STATE_DIR}）、日志、备份、凭据，以及文件根目录（${FBQ_ROOT}）。"
  echo "文件根目录里的文件在任何情况下都不会被本脚本删除。"
  local purge="$PURGE" rmuser=0
  if [ "$FORCE" != 1 ]; then
    interactive || die "非交互模式下需加 --force 才会执行卸载。"
    ask_yn "确认卸载？" n || die "已取消。"
    if [ "$purge" != 1 ]; then ask_yn "同时删除所有配置、数据库、MicroBin 内容、日志和凭据？（不可恢复）" n && purge=1; fi
  fi
  if [ "$purge" = 1 ] && [ "$USER_CREATED" = 1 ] && [ "$RUN_AS" != root ] && id "$RUN_AS" >/dev/null 2>&1; then
    if [ "$FORCE" = 1 ] || ask_yn "同时删除由本脚本创建的系统用户 ${RUN_AS}？" y; then rmuser=1; fi
  fi
  local n
  for n in fbq microbin; do svc_stop "$n"; done
  x_stop_all   # 同时停止并移除 cloudflared / Tailscale 服务（程序目录会被一并删除）
  remove_units; remove_hooks
  rm -rf "$BASE_DIR"
  ok "已移除服务、钩子与程序文件"
  if [ "$purge" = 1 ]; then
    rm -rf "$CONF_DIR" "$STATE_DIR" "$LOG_DIR" "$RUN_DIR" "$CRED_FILE"
    ok "已删除配置、数据、日志与凭据（备份仍保留在 ${BACKUP_DIR}）"
    [ "$rmuser" = 1 ] && userdel "$RUN_AS" >/dev/null 2>&1 && ok "已删除用户 ${RUN_AS}"
  else
    rm -rf "$RUN_DIR"
    info "已保留配置与数据；以后重新执行 install 会自动沿用，无需重新设置。"
  fi
  local self_real; self_real="$(readlink -f "${BASH_SOURCE[0]:-$0}" 2>/dev/null || true)"
  [ -f "$SELF_BIN" ] && rm -f "$SELF_BIN" && ok "已移除管理命令 ${APP}"
  [ -n "$self_real" ] && [ -f "$self_real" ] && echo "（你下载的脚本文件 ${self_real} 未被删除，可自行删除。）"
  info "卸载完成。"
}

# ======================= 独立模块：cloudflared / Tailscale =======================
# 与 FileBrowser Quantum / MicroBin 完全独立：各有各的程序、配置、日志和守护进程，
# 互不读写对方的设置；只共用同一套守护（ts-supervise）与登录自启钩子（ts-ensure）。
X_LIST="${CONF_DIR}/autostart.list"      # 独立模块的自启名单（每行一个服务名）
CF_BINARY="${BIN_DIR}/cloudflared"
CF_DIR="${CONF_DIR}/cf.d"                # 每条隧道一个 <名称>.env（含 token，权限 600）
CF_HOME="${STATE_DIR}/cloudflared"
TSN_STATE="${STATE_DIR}/tailscale"
TSN_SOCK="/var/run/tailscale/tailscaled.sock"
OPT_NAME=""; OPT_AUTHKEY=""; OPT_HOSTNAME=""; OPT_HTTPS=""; OPT_PROTO=""
EXTRA=()

# ------------------------- 通用：独立守护进程管理 ---------------------------
x_init() { init_state; init_rundir; detect_mode; }
x_prepare() { # 准备目录 / 依赖 / 守护 / 自启钩子（幂等）
  init_state; check_os; init_rundir; detect_mode; ensure_deps
  mkdir -p "$BIN_DIR" "$LAUNCH_DIR" "$TMP_DIR" "$CONF_DIR" "$STATE_DIR" "$LOG_DIR" "$CF_DIR" \
    || die "创建目录失败。"
  chmod 755 "$BASE_DIR" "$BIN_DIR" "$LAUNCH_DIR" "$CONF_DIR" "$STATE_DIR"
  chmod 750 "$LOG_DIR"; chmod 700 "$TMP_DIR" "$CF_DIR"
  if [ "$MODE" = supervisor ]; then write_supervisor; write_ensure; add_hooks; fi
  install_self
}
x_auto_add() { mkdir -p "$CONF_DIR"; grep -qxF "$1" "$X_LIST" 2>/dev/null || printf '%s\n' "$1" >> "$X_LIST"; }
x_auto_del() {
  [ -f "$X_LIST" ] || return 0
  { grep -vxF "$1" "$X_LIST" || true; } > "${X_LIST}.tmp"; mv -f "${X_LIST}.tmp" "$X_LIST"
}
x_unit_write() { # x_unit_write 服务名 说明
  local u; u="/etc/systemd/system/$(unit_name "$1")"
  cat > "${u}.tmp" <<EOF
[Unit]
Description=${APP}: $2
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=${LAUNCH_DIR}/$1.sh
Restart=on-failure
RestartSec=5
StandardOutput=append:${LOG_DIR}/$1.log
StandardError=inherit

[Install]
WantedBy=multi-user.target
EOF
  mv -f "${u}.tmp" "$u"; systemctl daemon-reload
}
x_enable() { # x_enable 服务名 说明 —— 设为自启
  if [ "$MODE" = systemd ]; then x_unit_write "$1" "$2"; systemctl enable "$(unit_name "$1")" >/dev/null 2>&1
  else x_auto_add "$1"; fi
}
x_disable() { # 取消自启（并移除 systemd 单元）
  if [ "$MODE" = systemd ]; then
    local u; u="/etc/systemd/system/$(unit_name "$1")"
    if [ -f "$u" ]; then systemctl disable --now "$(unit_name "$1")" >/dev/null 2>&1; rm -f "$u"; systemctl daemon-reload; fi
  fi
  x_auto_del "$1"
}
x_running() { if [ "$MODE" = systemd ]; then systemctl is-active --quiet "$(unit_name "$1")"; else sup_pid "$1" >/dev/null; fi; }
x_start() {
  local n="$1" i
  x_running "$n" && return 0
  [ -x "${LAUNCH_DIR}/${n}.sh" ] || { err "启动脚本缺失：${n}"; return 1; }
  rotate_log "$n"
  if [ "$MODE" = systemd ]; then systemctl start "$(unit_name "$n")"; return; fi
  rm -f "${RUN_DIR}/${n}.pid"
  if have setsid; then
    TS_RUN_DIR="$RUN_DIR" TS_LOG_DIR="$LOG_DIR" nohup setsid "${BIN_DIR}/ts-supervise" "$n" </dev/null >/dev/null 2>&1 &
  else
    TS_RUN_DIR="$RUN_DIR" TS_LOG_DIR="$LOG_DIR" nohup "${BIN_DIR}/ts-supervise" "$n" </dev/null >/dev/null 2>&1 &
  fi
  disown 2>/dev/null || true
  for i in $(seq 1 30); do sup_pid "$n" >/dev/null && return 0; sleep 0.1; done
  err "守护进程启动失败。"; return 1
}
x_stop() {
  local n="$1" p i
  if [ "$MODE" = systemd ]; then
    systemctl stop "$(unit_name "$n")" >/dev/null 2>&1
  elif p="$(sup_pid "$n")"; then
    kill -TERM "$p" 2>/dev/null
    for i in $(seq 1 15); do kill -0 "$p" 2>/dev/null || break; sleep 1; done
    if kill -0 "$p" 2>/dev/null; then kill -KILL -- "-$p" 2>/dev/null; kill -KILL "$p" 2>/dev/null; fi
  fi
  rm -f "${RUN_DIR}/${n}.pid"
  return 0
}
x_target_url() { # 端口号 / host:port / 完整地址 → 完整地址
  local t="$1"
  case "$t" in
    http://*|https://*|tcp://*|ssh://*|rdp://*|unix:*) printf '%s' "$t"; return 0 ;;
  esac
  if [[ "$t" =~ ^[0-9]+$ ]]; then valid_port "$t" || return 1; printf 'http://localhost:%s' "$t"; return 0; fi
  if [[ "$t" =~ ^[A-Za-z0-9.-]+:[0-9]+$ ]]; then printf 'http://%s' "$t"; return 0; fi
  return 1
}

# ------------------------------- cloudflared --------------------------------
cf_svc() { printf 'cloudflared-%s' "$1"; }
cf_arch() { case "$ARCH" in x86_64|amd64) echo amd64 ;; aarch64|arm64) echo arm64 ;; armv7l|armv7) echo arm ;; *) return 1 ;; esac; }
cf_inst_list() { local f; for f in "$CF_DIR"/*.env; do [ -e "$f" ] && basename "$f" .env; done; return 0; }
cf_inst_get() { # cf_inst_get 名称 变量名
  ( set +u; . "${CF_DIR}/$1.env" 2>/dev/null; eval "printf '%s' \"\${$2:-}\"" )
}
cf_url_of() { grep -ho 'https://[a-z0-9-]*\.trycloudflare\.com' "${LOG_DIR}/$(cf_svc "$1").log" 2>/dev/null | grep -v '^https://api\.' | tail -n 1; }
cf_default_name() { # 由目标地址生成默认名称：http://localhost:8081 → quick-8081
  local t="${1#*://}"
  t="${t#localhost:}"; t="${t#127.0.0.1:}"; t="${t%%/*}"
  t="${t//[^A-Za-z0-9]/-}"
  printf 'quick-%s' "$t"
}
install_cf_bin() { # install_cf_bin [force]
  local force="${1:-0}" a url tmp
  if [ "$force" != 1 ] && [ -x "$CF_BINARY" ] && elf_ok "$CF_BINARY"; then
    ok "cloudflared 已安装（$("$CF_BINARY" --version 2>/dev/null | head -n 1)）"; return 0
  fi
  a="$(cf_arch)" || { err "不支持的架构：${ARCH}"; return 1; }
  url="${TS_CF_URL:-https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${a}}"
  tmp="${TMP_DIR}/cloudflared.$$"
  info "下载 cloudflared（linux-${a}）"
  if ! fetch "$url" "$tmp"; then rm -f "$tmp"; err "下载失败。网络受限可加 --mirror 前缀，或用 TS_CF_URL 指定地址。"; return 1; fi
  if ! elf_ok "$tmp"; then rm -f "$tmp"; err "下载的文件不是有效的可执行程序（可能被网络劫持或地址有误）。"; return 1; fi
  install -m 755 "$tmp" "$CF_BINARY"; rm -f "$tmp"
  fixed "已安装 cloudflared（$("$CF_BINARY" --version 2>/dev/null | head -n 1)）"
}
cf_write_launcher() { # cf_write_launcher 名称
  local inst="$1" svc; svc="$(cf_svc "$1")"
  mkdir -p "$CF_HOME"
  {
    printf '#!/usr/bin/env bash\n# 由 %s v%s 生成，请勿手改（cf quick / cf token 会覆盖）\nset -u\ncd %q || exit 1\nexport HOME=%q\nCF_BIN=%q\n' \
      "$APP" "$VERSION" "$CF_HOME" "$CF_HOME" "$CF_BINARY"
    printf 'set -a\n. %q\nset +a\n' "${CF_DIR}/${inst}.env"
    cat <<'EOF'
proto="${CF_PROTOCOL:-http2}"
if [ "${CF_MODE:-quick}" = token ]; then
  export TUNNEL_TOKEN="$CF_TOKEN"
  exec "$CF_BIN" tunnel --no-autoupdate --protocol "$proto" run
else
  exec "$CF_BIN" tunnel --no-autoupdate --protocol "$proto" --url "$CF_TARGET"
fi
EOF
  } | write_atomic "${LAUNCH_DIR}/${svc}.sh" 755
}
cf_add_inst() { # cf_add_inst 名称 quick|token 目标 token
  local name="$1" mode="$2" target="$3" token="$4" f="${CF_DIR}/$1.env"
  mkdir -p "$CF_DIR"; chmod 700 "$CF_DIR"
  : > "$f"; chmod 600 "$f"
  env_set "$f" CF_MODE "$mode"
  env_set "$f" CF_PROTOCOL "${OPT_PROTO:-${TS_CF_PROTOCOL:-http2}}"
  [ "$mode" = quick ] && env_set "$f" CF_TARGET "$target"
  [ "$mode" = token ] && env_set "$f" CF_TOKEN "$token"
  cf_write_launcher "$name"
  x_enable "$(cf_svc "$name")" "cloudflared（${name}）"
}
cf_wait() { # cf_wait 名称 模式 → quick 时输出地址；0=成功
  local name="$1" mode="$2" i u log; log="${LOG_DIR}/$(cf_svc "$name").log"
  for ((i = 0; i < 45; i++)); do
    if [ "$mode" = quick ]; then
      u="$(cf_url_of "$name")"; [ -n "$u" ] && { printf '%s' "$u"; return 0; }
    else
      grep -q 'Registered tunnel connection' "$log" 2>/dev/null && return 0
    fi
    sleep 1
  done
  return 1
}
cf_launch() { # cf_launch 名称 模式 —— （重）启动并等待隧道建立
  local name="$1" mode="$2" svc u; svc="$(cf_svc "$name")"
  x_stop "$svc"; : > "${LOG_DIR}/${svc}.log"
  x_start "$svc" || { bad "cloudflared（${name}）启动失败"; return 1; }
  info "等待隧道建立（最多 45 秒）…"
  if u="$(cf_wait "$name" "$mode")"; then
    if [ "$mode" = quick ]; then
      ok "临时隧道已建立：${u}"
      echo "  （地址每次重启都会变化；随时查看：${APP} cf url）"
    else
      if [ -n "$(cf_inst_get "$name" CF_HOSTNAME)" ]; then ok "命名隧道已连接"
      else ok "命名隧道已连接。公共主机名请在 Cloudflare 后台（Zero Trust → Networks → Tunnels → Public Hostname）配置。"; fi
    fi
  else
    bad "45 秒内没有建立隧道"; show_log_tail "$svc"; return 1
  fi
}
cf_targets() { # 解析 EXTRA[0]：缺省=全部
  local t="${EXTRA[0]:-all}"
  if [ "$t" = all ]; then cf_inst_list; return 0; fi
  [ -f "${CF_DIR}/${t}.env" ] || { err "没有名为 ${t} 的隧道（${APP} cf status 查看）"; return 1; }
  printf '%s\n' "$t"
}
cf_usage() {
  cat <<EOF
cloudflared 隧道（独立模块）
  ${APP} cf install                    只安装 cloudflared（--force 重新下载）
  ${APP} cf quick [端口|地址] [--name N]   临时隧道：无需账号，随机 trycloudflare.com 地址（默认 8081）
  ${APP} cf token [TOKEN] [--name N]   命名隧道：使用 Cloudflare 后台生成的 token（固定域名）
  ${APP} cf api <名称> [端口|地址]      用 CF API 自动建隧道 <名称>.<根域名> 并映射到本地服务（默认 8081）
                                       需环境变量 CF_Token、ROOT_DOMAIN（CF_Account_ID 可省略）；--hostname 可指定完整域名
  ${APP} cf status                     查看所有隧道状态
  ${APP} cf url                        查看临时隧道的公网地址
  ${APP} cf start|stop|restart [名称]  控制隧道（缺省=全部）
  ${APP} cf logs [名称] [-f]           查看日志
  ${APP} cf remove 名称                删除一条隧道
  ${APP} cf uninstall                  卸载 cloudflared 及其所有隧道
可选：--protocol http2|quic|auto（默认 http2，容器里 UDP 常受限）
token 也可以用环境变量 TS_CF_TOKEN 传入，或直接粘贴 Cloudflare 页面给的整条
  “cloudflared service install eyJ…” 命令（脚本会自动提取 token，不会注册系统服务）。
EOF
}
cf_cmd_install() { x_prepare; install_cf_bin "$FORCE"; }
cf_cmd_quick() {
  x_prepare; install_cf_bin 0 || return 1
  local raw="${EXTRA[0]:-}" target name
  [ -n "$raw" ] || raw="$(ask "要暴露的本机端口或地址" "8081")"
  [ -n "$raw" ] || raw=8081
  target="$(x_target_url "$raw")" || die "目标无效：${raw}（填端口号如 8081，或完整地址如 http://localhost:8081）"
  case "$target" in http://*|https://*) ;; *) die "临时隧道只支持 HTTP/HTTPS 目标。" ;; esac
  name="${OPT_NAME:-$(cf_default_name "$target")}"
  valid_name "$name" || die "名称只能含字母、数字、_ . -"
  cf_add_inst "$name" quick "$target" ""
  cf_launch "$name" quick
}
cf_cmd_token() {
  x_prepare; install_cf_bin 0 || return 1
  local raw="${EXTRA[*]:-}" tok name
  [ -n "$raw" ] || raw="${TS_CF_TOKEN:-}"
  if [ -z "$raw" ] && interactive; then
    read -r -s -p "粘贴隧道 token（或整条 cloudflared service install … 命令）: " raw </dev/tty || raw=""
    printf '\n' >&2
  fi
  tok="$(printf '%s' "$raw" | grep -o 'eyJ[A-Za-z0-9+/=_-]*' | head -n 1)"
  [ -n "$tok" ] || die "没有识别到 token（应以 eyJ 开头）。用法：${APP} cf token <TOKEN>"
  name="${OPT_NAME:-named}"
  valid_name "$name" || die "名称只能含字母、数字、_ . -"
  cf_add_inst "$name" token "" "$tok"
  cf_launch "$name" token
}
# ---------------- cf api：用 CF API 自动建命名隧道 + DNS + 映射本地服务 ----------------
# 用法：CF_Token=... ROOT_DOMAIN=example.com [CF_Account_ID=...] tools-sandbox cf api <名称> [端口|地址]
# 结果：隧道 <名称>、域名 <名称>.<根域名>（橙云 CNAME → <隧道ID>.cfargotunnel.com）、入口规则 → 本地服务
# Token 权限：Zone→Zone Read、Zone→DNS Edit、Account→Cloudflare Tunnel Edit
CF_API="https://api.cloudflare.com/client/v4"
cfa_need_jq() {
  have jq && return 0
  have apt-get || { err "需要 jq，且系统没有 apt-get，请手动安装 jq。"; return 1; }
  info "安装 jq"
  DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends jq >/dev/null 2>&1 \
    || { apt-get update -qq >/dev/null 2>&1; DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends jq >/dev/null 2>&1; } \
    || { err "jq 安装失败。"; return 1; }
}
cfa() { # cfa 方法 路径 [JSON] → 输出响应；success=false 时返回 1 并打印错误
  local m="$1" p="$2" d="${3:-}" r
  if [ -n "$d" ]; then
    r="$(curl -sS -X "$m" "${CF_API}${p}" -H "Authorization: Bearer ${CFA_TOKEN}" -H 'Content-Type: application/json' --data "$d")" || { err "请求失败：${m} ${p}"; return 1; }
  else
    r="$(curl -sS -X "$m" "${CF_API}${p}" -H "Authorization: Bearer ${CFA_TOKEN}")" || { err "请求失败：${m} ${p}"; return 1; }
  fi
  if [ "$(printf '%s' "$r" | jq -r '.success // false' 2>/dev/null)" != true ]; then
    err "CF API 出错：${m} ${p}：$(printf '%s' "$r" | jq -c '.errors // .' 2>/dev/null || printf '%s' "$r")"
    return 1
  fi
  printf '%s' "$r"
}
cf_cmd_api() {
  x_prepare; install_cf_bin 0 || return 1
  cfa_need_jq || return 1
  CFA_TOKEN="${CF_Token:-${TS_CF_API_TOKEN:-}}"
  local acc="${CF_Account_ID:-${TS_CF_ACCOUNT_ID:-}}" root="${ROOT_DOMAIN:-${TS_CF_ROOT:-}}"
  local name="${EXTRA[0]:-}" raw="${EXTRA[1]:-8081}" target label host r zid tid ttok rid
  [ -n "$CFA_TOKEN" ] || die "缺少 CF_Token（Cloudflare API Token）。"
  [ -n "$root" ] || die "缺少 ROOT_DOMAIN（根域名，例如 example.com）。"
  [ -n "$name" ] || die "用法：CF_Token=… ROOT_DOMAIN=… ${APP} cf api <名称> [端口|地址]"
  valid_name "$name" || die "名称只能含字母、数字、_ . -"
  root="$(printf '%s' "$root" | tr 'A-Z' 'a-z')"; root="${root#.}"; root="${root%.}"
  label="$(printf '%s' "$name" | tr 'A-Z_' 'a-z-')"
  host="${OPT_HOSTNAME:-${label}.${root}}"
  [[ "$host" =~ ^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z0-9-]{2,}$ ]] || die "域名不合法：${host}（名称不能以 - 开头或结尾）"
  target="$(x_target_url "$raw")" || die "目标无效：${raw}（填端口号如 8081，或完整地址如 http://localhost:8081）"

  info "查找 zone：${root}"
  r="$(cfa GET "/zones?name=${root}")" || return 1
  zid="$(printf '%s' "$r" | jq -r '.result[0].id // empty')"
  [ -n "$zid" ] || die "在 Cloudflare 找不到 ${root}（确认已托管，且 token 有 Zone Read）。"
  [ -n "$acc" ] || acc="$(printf '%s' "$r" | jq -r '.result[0].account.id // empty')"
  [ -n "$acc" ] || die "缺少 CF_Account_ID，且无法从 zone 读出。"
  ok "zone ${zid}"

  info "查找/创建隧道：${name}"
  r="$(cfa GET "/accounts/${acc}/cfd_tunnel?name=${name}&is_deleted=false")" || return 1
  tid="$(printf '%s' "$r" | jq -r '.result[0].id // empty')"
  if [ -n "$tid" ]; then
    ok "复用已有隧道 ${tid}"
  else
    r="$(cfa POST "/accounts/${acc}/cfd_tunnel" "$(jq -nc --arg n "$name" '{name:$n,config_src:"cloudflare"}')")" || return 1
    tid="$(printf '%s' "$r" | jq -r '.result.id // empty')"
    [ -n "$tid" ] || die "创建隧道失败（没返回 ID）。"
    fixed "已创建隧道 ${tid}"
  fi
  r="$(cfa GET "/accounts/${acc}/cfd_tunnel/${tid}/token")" || return 1
  ttok="$(printf '%s' "$r" | jq -r '.result // empty')"
  [ -n "$ttok" ] || die "取隧道 token 失败。"

  info "写入入口规则：${host} → ${target}"
  cfa PUT "/accounts/${acc}/cfd_tunnel/${tid}/configurations" \
    "$(jq -nc --arg h "$host" --arg s "$target" '{config:{ingress:[{hostname:$h,service:$s},{service:"http_status:404"}]}}')" >/dev/null || return 1
  ok "入口规则已更新"

  info "写入 DNS：${host} CNAME ${tid}.cfargotunnel.com（橙云）"
  local rec; rec="$(jq -nc --arg n "$host" --arg c "${tid}.cfargotunnel.com" '{type:"CNAME",name:$n,content:$c,proxied:true,ttl:1}')"
  r="$(cfa GET "/zones/${zid}/dns_records?name=${host}")" || return 1
  if [ "$(printf '%s' "$r" | jq -r '[.result[] | select(.type != "CNAME")] | length')" != 0 ]; then
    die "${host} 已有 A/AAAA 等非 CNAME 记录，为免误删已停止；请先在 CF 后台删掉，或用 --hostname 换一个域名。"
  fi
  rid="$(printf '%s' "$r" | jq -r '.result[0].id // empty')"
  if [ -n "$rid" ]; then cfa PUT "/zones/${zid}/dns_records/${rid}" "$rec" >/dev/null || return 1; ok "DNS 已更新"
  else cfa POST "/zones/${zid}/dns_records" "$rec" >/dev/null || return 1; fixed "DNS 已创建"; fi

  cf_add_inst "$name" token "" "$ttok"
  local f="${CF_DIR}/${name}.env"
  env_set "$f" CF_HOSTNAME "$host"; env_set "$f" CF_TARGET "$target"; env_set "$f" CF_TUNNEL_ID "$tid"
  cf_launch "$name" token || return 1
  ok "完成：https://${host}  →  ${target}"
  fbq_autobind_url "$host" "$target"
}
fbq_autobind_url() { # 隧道指向 Quantum 端口且未设 externalUrl 时，自动设为隧道域名（分享链接才是完整地址）
  local host="$1" target="$2"
  [ -s "$SETTINGS" ] || return 0
  (
    init_state
    [ "$FBQ_ENABLED" = 1 ] || exit 0
    local port="${target##*:}"; port="${port%%/*}"
    [ "$port" = "$FBQ_PORT" ] || exit 0
    if [ -n "$FBQ_EXTERNAL_URL" ]; then
      [ "$FBQ_EXTERNAL_URL" = "https://${host}" ] || info "Quantum 已设 externalUrl=${FBQ_EXTERNAL_URL}，未改动（要换：${APP} install --fbq-url https://${host}）"
      exit 0
    fi
    FBQ_EXTERNAL_URL="https://${host}"; FBQ_TRUST_PROXY=1
    init_rundir; detect_mode
    save_settings && ensure_fbq_config && { ARG1=fbq; cmd_restart; } \
      && fixed "Quantum 分享链接已使用 https://${host}" \
      || warn "自动设置 externalUrl 失败，可手动：${APP} install --fbq-url https://${host} --trust-proxy"
  ) || true
}
cf_cmd_ctl() { # cf_cmd_ctl start|stop|restart
  x_init
  local act="$1" t n rc=0
  t="$(cf_targets)" || return 1
  [ -n "$t" ] || die "还没有隧道。先执行：${APP} cf quick 8081"
  for n in $t; do
    case "$act" in
      start) if x_running "$(cf_svc "$n")"; then ok "${n} 已在运行"; else cf_launch "$n" "$(cf_inst_get "$n" CF_MODE)" || rc=1; fi ;;
      stop) x_stop "$(cf_svc "$n")"; ok "${n} 已停止" ;;
      restart) cf_launch "$n" "$(cf_inst_get "$n" CF_MODE)" || rc=1 ;;
    esac
  done
  return "$rc"
}
cf_cmd_status() {
  x_init
  local n svc mode u list
  printf '%scloudflared%s\n' "$C_B" "$C_0"
  if [ -x "$CF_BINARY" ]; then ok "程序：$("$CF_BINARY" --version 2>/dev/null | head -n 1)"
  else bad "未安装（${APP} cf install）"; fi
  list="$(cf_inst_list)"
  [ -n "$list" ] || { echo "  还没有隧道。创建：${APP} cf quick 8081   或   ${APP} cf token <TOKEN>"; return 0; }
  for n in $list; do
    svc="$(cf_svc "$n")"; mode="$(cf_inst_get "$n" CF_MODE)"
    echo
    printf '%s%s%s  （%s）\n' "$C_B" "$n" "$C_0" "$([ "$mode" = quick ] && echo 临时隧道 || echo 命名隧道)"
    if x_running "$svc"; then ok "运行中"; else bad "未运行（${APP} cf start ${n}）"; fi
    if [ "$mode" = quick ]; then
      echo "  指向：$(cf_inst_get "$n" CF_TARGET)"
      if x_running "$svc"; then u="$(cf_url_of "$n")"; [ -n "$u" ] && echo "  公网地址：${u}"; fi
    else
      if [ -n "$(cf_inst_get "$n" CF_HOSTNAME)" ]; then
        echo "  公共地址：https://$(cf_inst_get "$n" CF_HOSTNAME)  →  $(cf_inst_get "$n" CF_TARGET)"
      else
        echo "  公共主机名：在 Cloudflare 后台配置"
      fi
    fi
    echo "  日志：${LOG_DIR}/${svc}.log"
  done
}
cf_cmd_url() {
  x_init
  local n found=0 u
  for n in $(cf_inst_list); do
    [ "$(cf_inst_get "$n" CF_MODE)" = quick ] || continue
    u="$(cf_url_of "$n")"
    if x_running "$(cf_svc "$n")" && [ -n "$u" ]; then printf '%s  %s  →  %s\n' "$n" "$u" "$(cf_inst_get "$n" CF_TARGET)"; found=1; fi
  done
  [ "$found" = 1 ] || { warn "没有运行中的临时隧道。创建：${APP} cf quick 8081"; return 1; }
}
cf_cmd_logs() {
  x_init
  local files=() n t
  t="$(cf_targets)" || return 1
  for n in $t; do [ -f "${LOG_DIR}/$(cf_svc "$n").log" ] && files+=("${LOG_DIR}/$(cf_svc "$n").log"); done
  [ "${#files[@]}" -gt 0 ] || die "还没有日志。"
  if [ "$FOLLOW" = 1 ]; then tail -n 50 -f "${files[@]}"; else tail -n 100 "${files[@]}"; fi
}
cf_remove_inst() { # cf_remove_inst 名称
  local svc; svc="$(cf_svc "$1")"
  x_stop "$svc"; x_disable "$svc"
  rm -f "${LAUNCH_DIR}/${svc}.sh" "${CF_DIR}/$1.env" "${LOG_DIR}/${svc}.log" "${LOG_DIR}/${svc}.log.1"
}
cf_cmd_remove() {
  x_init
  [ -n "${EXTRA[0]:-}" ] || die "用法：${APP} cf remove <名称>（${APP} cf status 查看名称）"
  [ -f "${CF_DIR}/${EXTRA[0]}.env" ] || die "没有名为 ${EXTRA[0]} 的隧道。"
  cf_remove_inst "${EXTRA[0]}"; ok "已删除隧道 ${EXTRA[0]}"
}
cf_cmd_uninstall() {
  x_init
  local n
  if [ "$FORCE" != 1 ]; then
    interactive || die "非交互模式下需加 --force 才会卸载。"
    ask_yn "确认卸载 cloudflared，并删除它的所有隧道配置（含 token）？" n || die "已取消。"
  fi
  for n in $(cf_inst_list); do cf_remove_inst "$n"; done
  rm -f "$CF_BINARY"; rm -rf "$CF_DIR" "$CF_HOME"
  ok "cloudflared 已卸载（FileBrowser / MicroBin / Tailscale 不受影响）"
}
cmd_cf() {
  case "${ARG1:-}" in
    install) cf_cmd_install ;;
    quick) cf_cmd_quick ;;
    token) cf_cmd_token ;;
    api|named|dns) cf_cmd_api ;;
    start|stop|restart) cf_cmd_ctl "$ARG1" ;;
    status|list|ls) cf_cmd_status ;;
    url) cf_cmd_url ;;
    logs) cf_cmd_logs ;;
    remove|rm|delete) cf_cmd_remove ;;
    uninstall) cf_cmd_uninstall ;;
    ""|help) cf_usage ;;
    *) err "未知子命令：cf ${ARG1}"; cf_usage; return 2 ;;
  esac
}

# -------------------------------- Tailscale ---------------------------------
tsn_arch() { case "$ARCH" in x86_64|amd64) echo amd64 ;; aarch64|arm64) echo arm64 ;; armv7l|armv7) echo arm ;; i386|i686) echo 386 ;; *) return 1 ;; esac; }
tsn_cli() { "${BIN_DIR}/tailscale" --socket="$TSN_SOCK" "$@"; }
tsn_installed() { [ -x "${BIN_DIR}/tailscale" ] && [ -x "${BIN_DIR}/tailscaled" ]; }
tsn_tarball() { # 查询官方静态包文件名
  local a name; a="$(tsn_arch)" || return 1
  name="$(curl -fsSL --connect-timeout 15 'https://pkgs.tailscale.com/stable/?mode=json' 2>/dev/null \
          | grep -o "\"${a}\": *\"tailscale_[0-9.]*_${a}\.tgz\"" | head -n 1 | grep -o "tailscale_[0-9.]*_${a}\.tgz")"
  if [ -z "$name" ]; then
    name="$(curl -fsSL --connect-timeout 15 'https://pkgs.tailscale.com/stable/' 2>/dev/null \
            | grep -o "tailscale_[0-9.]*_${a}\.tgz" | head -n 1)"
  fi
  [ -n "$name" ] && printf '%s' "$name"
}
install_tsn_bin() { # install_tsn_bin [force]
  local force="${1:-0}" url name d
  if [ "$force" != 1 ] && tsn_installed && elf_ok "${BIN_DIR}/tailscaled"; then
    ok "Tailscale 已安装（$("${BIN_DIR}/tailscale" version 2>/dev/null | head -n 1)）"; return 0
  fi
  url="${TS_TSN_URL:-}"
  if [ -z "$url" ]; then
    name="$(tsn_tarball)" || true
    [ -n "$name" ] || { err "查询不到 Tailscale 安装包（网络问题？）。可用 TS_TSN_URL 指定 .tgz 地址。"; return 1; }
    url="https://pkgs.tailscale.com/stable/${name}"
  fi
  d="$(mktemp -d -p "$TMP_DIR")" || { err "无法创建临时目录"; return 1; }
  info "下载 Tailscale：${url##*/}"
  if ! fetch "$url" "${d}/ts.tgz"; then rm -rf "$d"; err "下载失败。"; return 1; fi
  if ! tar -xzf "${d}/ts.tgz" -C "$d" 2>/dev/null; then rm -rf "$d"; err "解压失败（文件损坏？）。"; return 1; fi
  local a b
  a="$(find "$d" -type f -name tailscale -print -quit)"; b="$(find "$d" -type f -name tailscaled -print -quit)"
  if [ -z "$a" ] || [ -z "$b" ] || ! elf_ok "$a" || ! elf_ok "$b"; then rm -rf "$d"; err "安装包内容异常。"; return 1; fi
  install -m 755 "$a" "${BIN_DIR}/tailscale"; install -m 755 "$b" "${BIN_DIR}/tailscaled"
  rm -rf "$d"
  fixed "已安装 Tailscale（$("${BIN_DIR}/tailscale" version 2>/dev/null | head -n 1)）"
}
tsn_links() { # 让 tailscale / tailscaled 命令可直接使用（不覆盖已有的系统命令）
  local b
  for b in tailscale tailscaled; do
    if [ ! -e "/usr/local/bin/$b" ] || [ "$(readlink "/usr/local/bin/$b" 2>/dev/null)" = "${BIN_DIR}/$b" ]; then
      ln -sf "${BIN_DIR}/$b" "/usr/local/bin/$b"
    fi
  done
}
tsn_write_launcher() {
  {
    printf '#!/usr/bin/env bash\n# 由 %s v%s 生成，请勿手改\nset -u\n' "$APP" "$VERSION"
    printf 'mkdir -p /var/run/tailscale %q\n' "$TSN_STATE"
    printf 'exec %q --tun=userspace-networking --state=%q --statedir=%q --socket=%q\n' \
      "${BIN_DIR}/tailscaled" "${TSN_STATE}/tailscaled.state" "$TSN_STATE" "$TSN_SOCK"
  } | write_atomic "${LAUNCH_DIR}/tailscaled.sh" 755
}
tsn_setup_daemon() { # 安装程序 + 生成启动脚本 + 启动守护进程
  local i
  mkdir -p "$TSN_STATE"; chmod 700 "$TSN_STATE"
  install_tsn_bin "$FORCE" || return 1
  tsn_links; tsn_write_launcher
  x_enable tailscaled "Tailscale 守护进程"
  [ "$FORCE" = 1 ] && x_stop tailscaled
  x_start tailscaled || { bad "tailscaled 启动失败"; show_log_tail tailscaled; return 1; }
  for ((i = 0; i < 20; i++)); do [ -S "$TSN_SOCK" ] && return 0; sleep 1; done
  bad "tailscaled 没有创建控制接口（${TSN_SOCK}）"; show_log_tail tailscaled; return 1
}
tsn_logged_in() { tsn_cli status >/dev/null 2>&1; }
tsn_dns() { # 本机在 tailnet 里的域名
  tsn_cli status --json 2>/dev/null \
    | awk '/"Self"/{f=1} f && /"DNSName"/{gsub(/.*"DNSName": *"|",? *$/, ""); sub(/\.$/, ""); print; exit}'
}
tsn_usage() {
  cat <<EOF
Tailscale（独立模块，用户态网络模式，适合没有 TUN 设备的容器）
  ${APP} tailscale install                  安装并启动 tailscaled（--force 重新下载）
  ${APP} tailscale up [--auth-key KEY] [--hostname NAME]
                                            登录（无 KEY 时会打印登录链接；KEY 也可用环境变量 TS_AUTHKEY）
  ${APP} tailscale serve  <端口|地址> [--https-port 443|8443|10000]
                                            只在你的 tailnet 内部发布（需登录同一账号的设备访问）
  ${APP} tailscale funnel <端口|地址> [--https-port 443|8443|10000]
                                            发布到公网（Funnel）
  ${APP} tailscale off                      取消所有 serve / funnel 发布
  ${APP} tailscale status                   查看状态与当前发布
  ${APP} tailscale start|stop|restart       控制 tailscaled
  ${APP} tailscale logs [-f]                查看日志
  ${APP} tailscale logout                   退出登录（从 tailnet 移除本机）
  ${APP} tailscale uninstall [--purge]      卸载（--purge 同时删除登录状态）
别名：${APP} tsn …
首次使用 serve / funnel 前，需在 Tailscale 管理后台启用 MagicDNS 与 HTTPS 证书，
Funnel 还需在访问策略里允许本机使用（命令输出会给出需要点开的链接）。
EOF
}
tsn_cmd_install() { x_prepare; tsn_setup_daemon || return 1; info "tailscaled 已运行。下一步登录：${APP} tailscale up"; }
tsn_cmd_up() {
  x_prepare; tsn_setup_daemon || return 1
  local host="$OPT_HOSTNAME" key="${OPT_AUTHKEY:-${TS_AUTHKEY:-}}" args=(up --timeout=300s) dns
  if ! tsn_logged_in && [ -z "$host" ] && [ -z "$key" ]; then
    host="$(ask "设备名（决定域名前缀 名称.xxx.ts.net；直接回车=用系统主机名）" "")"
  fi
  [ -n "$host" ] && args+=(--hostname="$host")
  [ -n "$key" ] && args+=(--auth-key="$key")
  [ -z "$key" ] && info "如果下面出现登录链接，请在浏览器中打开并登录（最多等待 5 分钟）。"
  if tsn_cli "${args[@]}"; then
    dns="$(tsn_dns)"
    ok "已登录 Tailscale${dns:+，本机域名：${dns}}"
    echo "  下一步：${APP} tailscale serve 8081      （仅自己的设备访问）"
    echo "          ${APP} tailscale funnel 8081     （发布到公网）"
  else
    bad "登录没有完成。可重试：${APP} tailscale up"; return 1
  fi
}
tsn_cmd_expose() { # tsn_cmd_expose serve|funnel
  x_init
  local mode="$1" raw="${EXTRA[0]:-}" target hp dns url
  tsn_installed || die "尚未安装。先执行：${APP} tailscale install"
  [ -n "$raw" ] || die "用法：${APP} tailscale ${mode} <端口|地址> [--https-port 443|8443|10000]"
  target="$(x_target_url "$raw")" || die "目标无效：${raw}"
  case "$target" in http://*|https://*) ;; *) die "只支持 HTTP/HTTPS 目标。" ;; esac
  hp="${OPT_HTTPS:-443}"
  case "$hp" in 443|8443|10000) ;; *) die "--https-port 只能是 443、8443 或 10000。" ;; esac
  x_running tailscaled && [ -S "$TSN_SOCK" ] || die "tailscaled 未运行：${APP} tailscale start"
  tsn_logged_in || die "尚未登录。先执行：${APP} tailscale up"
  info "发布 ${target} → https 端口 ${hp}（${mode}）"
  if timeout 120 "${BIN_DIR}/tailscale" --socket="$TSN_SOCK" "$mode" --bg --https="$hp" "$target"; then
    dns="$(tsn_dns)"
    if [ -n "$dns" ]; then url="https://${dns}"; [ "$hp" = 443 ] || url="${url}:${hp}"; ok "访问地址：${url}"; fi
    [ "$mode" = funnel ] && echo "  已对公网开放：请确保目标服务设置了强密码。" \
      || echo "  仅限登录同一 Tailscale 账号的设备访问。"
  else
    bad "发布失败。若上面提示了链接，请先在管理后台启用 HTTPS 证书 / Funnel 权限，再重试。"; return 1
  fi
}
tsn_cmd_off() {
  x_init
  tsn_installed && x_running tailscaled || die "tailscaled 未运行。"
  tsn_cli serve reset && ok "已取消所有 serve / funnel 发布"
}
tsn_cmd_status() {
  x_init
  printf '%sTailscale%s\n' "$C_B" "$C_0"
  tsn_installed || { bad "未安装（${APP} tailscale install）"; return 0; }
  ok "程序：$("${BIN_DIR}/tailscale" version 2>/dev/null | head -n 1)"
  if x_running tailscaled; then ok "tailscaled 运行中"; else bad "tailscaled 未运行（${APP} tailscale start）"; return 0; fi
  echo; tsn_cli status 2>&1 | head -n 20
  echo; echo "当前发布（serve / funnel）："; tsn_cli serve status 2>&1 | head -n 20
  echo; echo "日志：${LOG_DIR}/tailscaled.log"
}
tsn_cmd_ctl() { # start|stop|restart
  x_init
  tsn_installed || die "尚未安装。先执行：${APP} tailscale install"
  case "$1" in
    start) x_start tailscaled && ok "tailscaled 已启动" ;;
    stop) x_stop tailscaled; ok "tailscaled 已停止" ;;
    restart) x_stop tailscaled; x_start tailscaled && ok "tailscaled 已重启" ;;
  esac
}
tsn_cmd_logs() {
  x_init
  [ -f "${LOG_DIR}/tailscaled.log" ] || die "还没有日志。"
  if [ "$FOLLOW" = 1 ]; then tail -n 50 -f "${LOG_DIR}/tailscaled.log"; else tail -n 100 "${LOG_DIR}/tailscaled.log"; fi
}
tsn_cmd_logout() {
  x_init
  tsn_installed && x_running tailscaled || die "tailscaled 未运行。"
  tsn_cli logout && ok "已退出登录"
}
tsn_cmd_uninstall() {
  x_init
  if [ "$FORCE" != 1 ]; then
    interactive || die "非交互模式下需加 --force 才会卸载。"
    ask_yn "确认卸载 Tailscale（停止服务并删除程序；加 --purge 才会连登录状态一起删）？" n || die "已取消。"
  fi
  tsn_remove_all "$PURGE"
  ok "Tailscale 已卸载（FileBrowser / MicroBin / cloudflared 不受影响）"
  [ "$PURGE" = 1 ] || echo "  已保留登录状态（${TSN_STATE}）；重新安装后无需再登录。彻底清除加 --purge。"
}
tsn_remove_all() { # tsn_remove_all [purge]
  local b
  x_stop tailscaled; x_disable tailscaled
  rm -f "${LAUNCH_DIR}/tailscaled.sh" "${LOG_DIR}/tailscaled.log" "${LOG_DIR}/tailscaled.log.1"
  for b in tailscale tailscaled; do
    [ "$(readlink "/usr/local/bin/$b" 2>/dev/null)" = "${BIN_DIR}/$b" ] && rm -f "/usr/local/bin/$b"
    rm -f "${BIN_DIR}/$b"
  done
  [ "${1:-0}" = 1 ] && rm -rf "$TSN_STATE"
  return 0
}
cmd_tsn() {
  case "${ARG1:-}" in
    install) tsn_cmd_install ;;
    up|login) tsn_cmd_up ;;
    serve) tsn_cmd_expose serve ;;
    funnel) tsn_cmd_expose funnel ;;
    off|reset) tsn_cmd_off ;;
    status) tsn_cmd_status ;;
    start|stop|restart) tsn_cmd_ctl "$ARG1" ;;
    logs) tsn_cmd_logs ;;
    logout) tsn_cmd_logout ;;
    uninstall) tsn_cmd_uninstall ;;
    ""|help) tsn_usage ;;
    *) err "未知子命令：tailscale ${ARG1}"; tsn_usage; return 2 ;;
  esac
}
x_stop_all() { # 主脚本卸载时：停掉并移除两个独立模块的服务
  local n
  for n in $(cf_inst_list); do cf_remove_inst "$n"; done
  tsn_remove_all 0
}

# --------------------- 子菜单（主菜单的 13 / 14 项） ---------------------
menu_cf() {
  local c v
  while :; do
    echo; printf '%s== cloudflared 隧道 ==%s\n' "$C_B" "$C_0"
    cat <<'EOF'
  1) 安装 cloudflared            6) 启动
  2) 临时隧道（quick）           7) 停止
  3) 命名隧道（token）           8) 重启
  4) 状态                        9) 日志
  5) 查看临时隧道地址           10) 删除某条隧道
 11) 卸载 cloudflared            0) 返回
EOF
    read -r -p "请选择: " c </dev/tty || return 0
    ARG1=""; EXTRA=()
    case "$c" in
      1) ARG1=install ;; 4) ARG1=status ;; 5) ARG1=url ;; 6) ARG1=start ;; 7) ARG1=stop ;; 8) ARG1=restart ;;
      9) ARG1=logs ;; 11) ARG1=uninstall ;;
      2) ARG1=quick; read -r -p "端口或地址 [8081]: " v </dev/tty || v=""; [ -n "$v" ] && EXTRA=("$v") ;;
      3) ARG1=token ;;
      10) ARG1=remove; read -r -p "要删除的隧道名称: " v </dev/tty || v=""; EXTRA=("$v") ;;
      0|q|Q) return 0 ;;
      *) warn "无效选项"; continue ;;
    esac
    ( cmd_cf )
  done
}
menu_tsn() {
  local c v
  while :; do
    echo; printf '%s== Tailscale ==%s\n' "$C_B" "$C_0"
    cat <<'EOF'
  1) 安装并启动 tailscaled        6) 取消所有发布
  2) 登录（tailscale up）          7) 启动 / 停止 / 重启
  3) 发布到 tailnet（serve）       8) 日志
  4) 发布到公网（funnel）          9) 退出登录
  5) 状态                         10) 卸载
  0) 返回
EOF
    read -r -p "请选择: " c </dev/tty || return 0
    ARG1=""; EXTRA=()
    case "$c" in
      1) ARG1=install ;; 2) ARG1=up ;; 5) ARG1=status ;; 6) ARG1=off ;; 8) ARG1=logs ;; 9) ARG1=logout ;; 10) ARG1=uninstall ;;
      3|4) [ "$c" = 3 ] && ARG1=serve || ARG1=funnel
           read -r -p "要发布的端口或地址 [8081]: " v </dev/tty || v=""; EXTRA=("${v:-8081}")
           read -r -p "https 端口 443/8443/10000 [443]: " v </dev/tty || v=""; OPT_HTTPS="$v" ;;
      7) read -r -p "输入 start / stop / restart: " v </dev/tty || v=""; ARG1="$v" ;;
      0|q|Q) return 0 ;;
      *) warn "无效选项"; continue ;;
    esac
    ( cmd_tsn )
  done
}

# ------------------------------ 菜单与入口 ----------------------------------
usage() { awk 'NR>1 && /^#/ { sub(/^# ?/, ""); print; next } NR>1 { exit }' "${BASH_SOURCE[0]:-$0}" 2>/dev/null; }
run_cmd_by_name() {
  case "$1" in
    install) cmd_install ;; reinstall) cmd_reinstall ;; redeploy) cmd_redeploy ;; repair) cmd_repair ;;
    status) cmd_status ;; start) cmd_start ;; stop) cmd_stop ;; restart) cmd_restart ;;
    passwd) cmd_passwd ;; logs) cmd_logs ;; backup) cmd_backup ;; creds) cmd_creds ;;
    uninstall) cmd_uninstall ;; ensure) cmd_ensure ;;
    cf) cmd_cf ;; tailscale|tsn) cmd_tsn ;;
    *) err "未知命令：$1"; usage; return 2 ;;
  esac
}
menu() {
  local c
  while :; do
    echo
    printf '%s== %s v%s ==%s\n' "$C_B" "$APP" "$VERSION" "$C_0"
    cat <<'EOF'
  1) 安装 / 更新（保留配置与数据）      7) 停止服务
  2) 重新安装（重下程序，保留数据）      8) 重启服务
  3) 重新部署（备份后清空，全新部署）    9) 重置管理员密码
  4) 修复（自检并修复）                 10) 查看日志
  5) 查看状态                           11) 备份
  6) 启动服务                           12) 卸载
 13) cloudflared 隧道（独立模块）       14) Tailscale（独立模块）
  0) 退出
EOF
    read -r -p "请选择: " c </dev/tty || return 0
    ARG1=""
    case "$c" in
      1) ( run_cmd_by_name install ) ;; 2) ( run_cmd_by_name reinstall ) ;; 3) ( run_cmd_by_name redeploy ) ;;
      4) ( run_cmd_by_name repair ) ;; 5) ( run_cmd_by_name status ) ;; 6) ( run_cmd_by_name start ) ;;
      7) ( run_cmd_by_name stop ) ;; 8) ( run_cmd_by_name restart ) ;; 9) ( run_cmd_by_name passwd ) ;;
      10) ( run_cmd_by_name logs ) ;; 11) ( run_cmd_by_name backup ) ;; 12) ( run_cmd_by_name uninstall ) ;;
      13) ( menu_cf ) ;; 14) ( menu_tsn ) ;;
      0|q|Q) return 0 ;;
      *) warn "无效选项" ;;
    esac
  done
}
parse_args() {
  CMD=""; ARG1=""
  while [ $# -gt 0 ]; do
    case "$1" in
      -h|--help) CMD="help" ;;
      -y|--yes) ASSUME_YES=1 ;;
      --force) FORCE=1 ;;
      --purge) PURGE=1 ;;
      --reconfigure) RECONFIGURE=1 ;;
      -f|--follow) FOLLOW=1 ;;
      --trust-proxy) O_FBQ_TRUST_PROXY=1 ;;
      --mb-upload) O_MB_UPLOAD=1 ;;
      --mb-no-upload) O_MB_UPLOAD=0 ;;
      --only) shift
        case "${1:-}" in
          fbq) O_FBQ_ENABLED=1; O_MB_ENABLED=0 ;;
          microbin|mb) O_FBQ_ENABLED=0; O_MB_ENABLED=1 ;;
          both|all) O_FBQ_ENABLED=1; O_MB_ENABLED=1 ;;
          *) die "--only 取值：fbq | microbin | both" ;;
        esac ;;
      --name|--auth-key|--hostname|--https-port|--protocol)
        local xopt="$1"; shift; [ $# -gt 0 ] || die "${xopt} 需要一个参数"
        case "$xopt" in
          --name) OPT_NAME="$1" ;; --auth-key) OPT_AUTHKEY="$1" ;; --hostname) OPT_HOSTNAME="$1" ;;
          --https-port) OPT_HTTPS="$1" ;; --protocol) OPT_PROTO="$1" ;;
        esac ;;
      --fbq-port|--mb-port|--bind|--root|--run-as|--admin|--mb-admin|--mb-max-mb|--fbq-url|--mirror)
        local opt="$1"; shift; [ $# -gt 0 ] || die "${opt} 需要一个参数"
        case "$opt" in
          --fbq-port) O_FBQ_PORT="$1" ;; --mb-port) O_MB_PORT="$1" ;;
          --bind) O_FBQ_BIND="$1"; O_MB_BIND="$1" ;;
          --root) O_FBQ_ROOT="$1" ;; --run-as) O_RUN_AS="$1" ;;
          --admin) O_FBQ_ADMIN="$1" ;; --mb-admin) O_MB_ADMIN="$1" ;; --mb-max-mb) O_MB_MAX_MB="$1" ;;
          --fbq-url) O_FBQ_EXTERNAL_URL="$1" ;; --mirror) O_GH_MIRROR="$1" ;;
        esac ;;
      -*) die "未知选项：$1（--help 查看用法）" ;;
      *) if [ -z "$CMD" ]; then CMD="$1"; elif [ -z "$ARG1" ]; then ARG1="$1"; else EXTRA+=("$1"); fi ;;
    esac
    shift
  done
}
main() {
  capture_env_overrides
  parse_args "$@"
  detect_tty
  case "$CMD" in cf|tailscale|tsn) ;; *) [ "${#EXTRA[@]}" -eq 0 ] || die "多余的参数：${EXTRA[0]}" ;; esac
  if [ "$CMD" = help ]; then usage; return 0; fi
  [ "$(id -u)" -eq 0 ] || die "请以 root 运行。"
  if [ -z "$CMD" ]; then
    if [ "$HAVE_TTY" = 1 ]; then menu; return 0; fi
    usage; return 0
  fi
  run_cmd_by_name "$CMD"
}

if [ "${TS_SOURCED:-0}" != 1 ]; then
  main "$@"
fi
