#!/bin/sh
# ==============================================================================
# shoes VPS 一键部署与自动配置脚本 (Debian / Alpine, POSIX sh)
#
# 功能:
#   1. 自动检测系统 (Debian / Alpine) 与 CPU 架构 (x86_64 / arm64 / armv7 / mips)
#   2. 自动下载官方 Release 二进制并校验 SHA256SUMS
#   3. 按 shoes 官方文档配置证书源 (内置 ACME / 已有或粘贴域名证书 / 自签证书)
#   4. 交互式多选并自动配置协议与端口 (随机端口或指定端口):
#        - VLESS + WebSocket (Cloudflare CDN)
#        - AnyTLS
#        - Hysteria2 (QUIC)
#        - VLESS + Reality (+ Vision)
#   5. 使用 `shoes check` 校验配置、配置 systemd / OpenRC 守护服务与防火墙/内核调优
#   6. 生成可直接导入 v2rayN 的节点链接与 Base64 订阅内容
#
# 用法:
#   sh install.sh
#   SHOES_REPO=dabogeeee/shoes SHOES_VERSION=v0.3.8 sh install.sh
# ==============================================================================

set -eu

# ---- 脚本版本与更新源 ----
SCRIPT_VERSION="1.1.1"
SHOES_SCRIPT_URL="${SHOES_SCRIPT_URL:-https://raw.githubusercontent.com/dabogeeee/shoes/master/install.sh}"

# ---- 可通过环境变量覆盖的默认参数 ----
SHOES_REPO="${SHOES_REPO:-cfal/shoes}"
SHOES_VERSION="${SHOES_VERSION:-latest}"
SHOES_LIBC="${SHOES_LIBC:-musl}" # musl(推荐,静态链接兼容所有Debian/Alpine) 或 gnu(仅Debian)

SHOES_BIN="${SHOES_BIN:-/usr/local/bin/shoes}"
SHOES_CTL="${SHOES_CTL:-/usr/local/bin/shoes-ctl}"
SHOES_CONF_DIR="${SHOES_CONF_DIR:-/etc/shoes}"
SHOES_CONF_FILE="${SHOES_CONF_DIR}/config.yaml"
SHOES_STATE_FILE="${SHOES_CONF_DIR}/state.env"
SHOES_CERT_DIR="${SHOES_CONF_DIR}/certs"
SHOES_STATE_DIR="${SHOES_STATE_DIR:-/var/lib/shoes}"
SHOES_LOG_DIR="${SHOES_LOG_DIR:-/var/log/shoes}"
SHOES_DOC_DIR="${SHOES_DOC_DIR:-/usr/share/doc/shoes}"
SHOES_NODES_FILE="${SHOES_CONF_DIR}/nodes.txt"
SHOES_SUB_FILE="${SHOES_CONF_DIR}/subscription_base64.txt"
SHOES_SUMMARY_FILE="${SHOES_CONF_DIR}/summary.txt"

# Cloudflare 官方免费版代理端口列表
CF_HTTPS_PORTS="443 2053 2083 2087 2096 8443"
CF_HTTP_PORTS="80 8080 8880 2052 2082 2086 2095"

# ---- 运行时全局状态变量 ----
OS_FAMILY=""
OS_ID=""
OS_PRETTY=""
PKG_MGR=""
INIT_SYS=""
ARCH_RAW=""
ARCH_NORM=""
TARGET_TRIPLE=""

PUBLIC_IPV4=""
PUBLIC_IPV6=""
DEFAULT_PUBLIC_IP=""
BIND_MODE="ipv4" # dual | ipv4 | split

USED_TCP_PORTS=""
USED_UDP_PORTS=""

# 协议开关
ENABLE_VLESS_WS=0
ENABLE_ANYTLS=0
ENABLE_HY2=0
ENABLE_REALITY=0

# VLESS + WS (CF) 配置
VLESS_WS_ORIGIN_TLS=1     # 1=WSS(TLS回源,适配CF Full/Full Strict), 0=WS(HTTP回源,适配CF Flexible)
VLESS_WS_EDGE_TLS=1       # 1=客户端连CF用TLS, 0=客户端连CF用HTTP
VLESS_WS_DOMAIN=""
VLESS_WS_CONNECT_HOST=""  # 可选 CF 优选 IP / 优选域名
VLESS_WS_PORT=""
VLESS_WS_EDGE_PORT=""
VLESS_WS_PATH=""
VLESS_WS_UUID=""

# 证书配置
NEEDS_CERT=0
CERT_TYPE="none"          # none | acme | files | selfsigned
CERT_DOMAIN=""            # 证书域名 / SNI
CERT_TRUST_DIRECT=1       # 1=受公共CA信任(insecure=0), 0=自签或CF Origin CA(直连insecure=1)
CERT_PATH=""
KEY_PATH=""
ACME_DOMAINS=""           # 空格分隔的 ACME 域名列表
ACME_DIR_URL="https://acme-v02.api.letsencrypt.org/directory"
ACME_ENV_TAG="prod"
ACME_TOS_URL=""
ACME_EMAIL=""
ACME_CHALLENGE="http01"   # http01 | tls_alpn01
ACME_HTTP_PORT="80"
ACME_STATE_DIR=""

# AnyTLS 配置
ANYTLS_PORT=""
ANYTLS_PASSWORD=""
ANYTLS_CONNECT_HOST=""

# Hysteria2 配置
HY2_PORT=""
HY2_PASSWORD=""
HY2_CONNECT_HOST=""

# Reality 配置
REALITY_PORT=""
REALITY_SNI="www.microsoft.com"
REALITY_DEST="www.microsoft.com:443"
REALITY_PRIV_KEY=""
REALITY_PUB_KEY=""
REALITY_SHORT_ID=""
REALITY_UUID=""
REALITY_VISION=1
REALITY_CONNECT_HOST=""

# 节点备注前缀
NODE_PREFIX="shoes"

# ---- 终端输出工具 ----
if [ -t 1 ]; then
    C_RESET='\033[0m'
    C_BOLD='\033[1m'
    C_RED='\033[31m'
    C_GREEN='\033[32m'
    C_YELLOW='\033[33m'
    C_BLUE='\033[34m'
    C_CYAN='\033[36m'
else
    C_RESET=''
    C_BOLD=''
    C_RED=''
    C_GREEN=''
    C_YELLOW=''
    C_BLUE=''
    C_CYAN=''
fi

info()    { printf "${C_BLUE}[INFO]${C_RESET} %s\n" "$*"; }
ok()      { printf "${C_GREEN}[ OK ]${C_RESET} %s\n" "$*"; }
warn()    { printf "${C_YELLOW}[WARN]${C_RESET} %s\n" "$*"; }
err()     { printf "${C_RED}[ERR ]${C_RESET} %s\n" "$*" >&2; }
die()     { err "$*"; exit 1; }
hr()      { printf '%s\n' "------------------------------------------------------------------------"; }
section() {
    printf '\n'
    hr
    printf "${C_BOLD}${C_CYAN}  %s${C_RESET}\n" "$*"
    hr
}

# ---- 交互输入工具 (兼容 curl | sh 管道场景) ----
read_line() {
    _rl_var="$1"
    if [ "${SHOES_USE_STDIN:-0}" = "1" ] || [ -t 0 ]; then
        IFS= read -r _rl_val || _rl_val=""
    elif [ -r /dev/tty ]; then
        IFS= read -r _rl_val < /dev/tty || _rl_val=""
    else
        IFS= read -r _rl_val || _rl_val=""
    fi
    # 去除尾部可能的 CR
    _rl_val=$(printf '%s' "$_rl_val" | tr -d '\r')
    eval "$_rl_var=\$_rl_val"
}

ask() {
    _ask_prompt="$1"
    _ask_default="${2-}"
    _ask_out_var="$3"
    if [ -n "$_ask_default" ]; then
        printf '%s [%s]: ' "$_ask_prompt" "$_ask_default"
    else
        printf '%s: ' "$_ask_prompt"
    fi
    read_line _ask_ans
    if [ -z "$_ask_ans" ]; then
        _ask_ans="$_ask_default"
    fi
    eval "$_ask_out_var=\$_ask_ans"
}

ask_yn() {
    _yn_prompt="$1"
    _yn_default="${2:-Y}"
    while :; do
        if [ "$_yn_default" = "Y" ] || [ "$_yn_default" = "y" ]; then
            printf '%s [Y/n]: ' "$_yn_prompt"
        else
            printf '%s [y/N]: ' "$_yn_prompt"
        fi
        read_line _yn_ans
        if [ -z "$_yn_ans" ]; then _yn_ans="$_yn_default"; fi
        case "$_yn_ans" in
            [Yy]|[Yy][Ee][Ss]) return 0 ;;
            [Nn]|[Nn][Oo])     return 1 ;;
            *) warn "请输入 y 或 n。" ;;
        esac
    done
}

# ---- 字符串 / 编码 / 随机生成工具 (100% POSIX + BusyBox 兼容) ----
to_lower() {
    printf '%s' "$1" | tr 'ABCDEFGHIJKLMNOPQRSTUVWXYZ' 'abcdefghijklmnopqrstuvwxyz'
}

trim_ws() {
    printf '%s' "$1" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//'
}

yaml_quote() {
    # 转义反斜杠和双引号并包裹在双引号内
    _yq_esc=$(printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g')
    printf '"%s"' "$_yq_esc"
}

shell_quote() {
    # POSIX 单引号安全转义，用于持久化 state.env
    _sq_esc=$(printf '%s' "$1" | sed "s/'/'\\\\''/g")
    printf "'%s'" "$_sq_esc"
}

recompute_needs_cert() {
    NEEDS_CERT=0
    if [ "$ENABLE_ANYTLS" -eq 1 ] || [ "$ENABLE_HY2" -eq 1 ]; then
        NEEDS_CERT=1
    fi
    if [ "$ENABLE_VLESS_WS" -eq 1 ] && [ "$VLESS_WS_ORIGIN_TLS" -eq 1 ]; then
        NEEDS_CERT=1
    fi
    return 0
}

rebuild_reserved_ports() {
    _rrp_exclude="${1-}"
    USED_TCP_PORTS=""
    USED_UDP_PORTS=""
    if [ "$ENABLE_VLESS_WS" -eq 1 ] && [ "$_rrp_exclude" != "vless_ws" ] && [ -n "$VLESS_WS_PORT" ]; then
        reserve_port "tcp" "$VLESS_WS_PORT"
    fi
    if [ "$ENABLE_ANYTLS" -eq 1 ] && [ "$_rrp_exclude" != "anytls" ] && [ -n "$ANYTLS_PORT" ]; then
        reserve_port "tcp" "$ANYTLS_PORT"
    fi
    if [ "$ENABLE_REALITY" -eq 1 ] && [ "$_rrp_exclude" != "reality" ] && [ -n "$REALITY_PORT" ]; then
        reserve_port "tcp" "$REALITY_PORT"
    fi
    if [ "$CERT_TYPE" = "acme" ] && [ "$ACME_CHALLENGE" = "http01" ] && [ "$_rrp_exclude" != "acme_http" ] && [ -n "$ACME_HTTP_PORT" ]; then
        reserve_port "tcp" "$ACME_HTTP_PORT"
    fi
    if [ "$ENABLE_HY2" -eq 1 ] && [ "$_rrp_exclude" != "hy2" ] && [ -n "$HY2_PORT" ]; then
        reserve_port "udp" "$HY2_PORT"
    fi
    return 0
}

save_state() {
    _ss_out="${1:-$SHOES_STATE_FILE}"
    mkdir -p "$(dirname "$_ss_out")"
    _ss_tmp="${_ss_out}.tmp"
    {
        printf '# shoes setup persisted state (script v%s)\n' "$SCRIPT_VERSION"
        for _ss_k in \
            BIND_MODE DEFAULT_PUBLIC_IP \
            ENABLE_VLESS_WS ENABLE_ANYTLS ENABLE_HY2 ENABLE_REALITY \
            VLESS_WS_ORIGIN_TLS VLESS_WS_EDGE_TLS VLESS_WS_DOMAIN VLESS_WS_CONNECT_HOST \
            VLESS_WS_PORT VLESS_WS_EDGE_PORT VLESS_WS_PATH VLESS_WS_UUID \
            NEEDS_CERT CERT_TYPE CERT_DOMAIN CERT_TRUST_DIRECT CERT_PATH KEY_PATH \
            ACME_DOMAINS ACME_DIR_URL ACME_ENV_TAG ACME_TOS_URL ACME_EMAIL \
            ACME_CHALLENGE ACME_HTTP_PORT ACME_STATE_DIR \
            ANYTLS_PORT ANYTLS_PASSWORD ANYTLS_CONNECT_HOST \
            HY2_PORT HY2_PASSWORD HY2_CONNECT_HOST \
            REALITY_PORT REALITY_SNI REALITY_DEST REALITY_PRIV_KEY REALITY_PUB_KEY \
            REALITY_SHORT_ID REALITY_UUID REALITY_VISION REALITY_CONNECT_HOST \
            NODE_PREFIX
        do
            eval "_ss_v=\${${_ss_k}-}"
            printf '%s=%s\n' "$_ss_k" "$(shell_quote "$_ss_v")"
        done
    } > "$_ss_tmp"
    chmod 600 "$_ss_tmp"
    mv -f "$_ss_tmp" "$_ss_out"
    return 0
}

load_state() {
    _ls_file="${1:-$SHOES_STATE_FILE}"
    if [ ! -r "$_ls_file" ]; then
        return 1
    fi
    # shellcheck disable=SC1090
    . "$_ls_file"
    recompute_needs_cert
    return 0
}

urlencode() {
    # RFC 3986 按字节编码，完整支持中文 UTF-8 与特殊符号
    if [ -z "${1-}" ]; then
        return 0
    fi
    printf '%s' "$1" | od -An -v -tx1 | tr -s ' \t\r\n' '\n' | awk '
    BEGIN {
        for (i = 0; i < 256; i++) {
            hex = sprintf("%02x", i)
            HEX[hex] = sprintf("%02X", i)
            CH[hex]  = sprintf("%c", i)
        }
    }
    /^[0-9a-fA-F][0-9a-fA-F]$/ {
        h = tolower($0)
        c = CH[h]
        if (c ~ /^[A-Za-z0-9._~-]$/) {
            printf "%s", c
        } else {
            printf "%%%s", HEX[h]
        }
    }'
}

b64_encode() {
    # 不使用 GNU 专属的 -w 0，兼容 Alpine BusyBox base64
    base64 | tr -d '\r\n'
}

format_uri_host() {
    # IPv6 地址在 URI 中必须加方括号
    _fh="$1"
    case "$_fh" in
        \[*\]) printf '%s' "$_fh" ;;
        *:*)   printf '[%s]' "$_fh" ;;
        *)     printf '%s' "$_fh" ;;
    esac
}

is_ipv4() {
    printf '%s' "$1" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$'
}

is_ipv6() {
    case "$1" in
        *:*) return 0 ;;
        *)   return 1 ;;
    esac
}

is_valid_domain() {
    # 遵循 shoes ACME/DNS 规范: 小写 ASCII 域名，不含通配符、IP、空格或连续点
    _dom="$1"
    [ -n "$_dom" ] || return 1
    [ "${#_dom}" -le 253 ] || return 1
    case "$_dom" in
        *.* ) ;;
        *   ) return 1 ;;
    esac
    if is_ipv4 "$_dom" || is_ipv6 "$_dom"; then
        return 1
    fi
    printf '%s' "$_dom" | grep -Eq '^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+$'
}

is_valid_port() {
    case "$1" in
        ''|*[!0-9]*) return 1 ;;
    esac
    [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
}

word_in_list() {
    _wil_needle="$1"
    _wil_list="$2"
    for _wil_item in $_wil_list; do
        if [ "$_wil_item" = "$_wil_needle" ]; then
            return 0
        fi
    done
    return 1
}

rand_u16() {
    _ru_val=$(od -An -N2 -tu2 /dev/urandom 2>/dev/null | tr -d ' \t\r\n' || true)
    if [ -z "$_ru_val" ]; then
        _ru_val=$(awk 'BEGIN { srand(); print int(rand()*65535) }')
    fi
    printf '%s' "$_ru_val"
}

rand_range() {
    _rr_min="$1"
    _rr_max="$2"
    _rr_span=$(( _rr_max - _rr_min + 1 ))
    _rr_num=$(rand_u16)
    printf '%s' $(( _rr_min + (_rr_num % _rr_span) ))
}

rand_hex() {
    _rh_bytes="$1"
    if command -v openssl >/dev/null 2>&1; then
        openssl rand -hex "$_rh_bytes"
    else
        od -An -v -N"$_rh_bytes" -tx1 /dev/urandom | tr -d ' \t\r\n'
    fi
}

rand_password() {
    # 24 位 URL 安全随机字母数字密码
    _rp_len="${1:-24}"
    if command -v openssl >/dev/null 2>&1; then
        openssl rand -base64 36 | tr -dc 'A-Za-z0-9' | cut -c1-"$_rp_len"
    else
        tr -dc 'A-Za-z0-9' < /dev/urandom | head -c "$_rp_len"
    fi
}

gen_uuid() {
    if [ -x "$SHOES_BIN" ]; then
        _gu_out=$("$SHOES_BIN" generate-vless-user-id 2>/dev/null | awk -F': ' '/VLESS\/VMESS User ID:/ {print $2}' | tr -d '\r\n ' || true)
        if [ -n "$_gu_out" ]; then
            printf '%s' "$_gu_out"
            return 0
        fi
    fi
    if [ -r /proc/sys/kernel/random/uuid ]; then
        cat /proc/sys/kernel/random/uuid
        return 0
    fi
    # 纯 hex 构造 UUID v4
    _gu_h=$(rand_hex 16)
    printf '%s-%s-4%s-a%s-%s' \
        "$(printf '%s' "$_gu_h" | cut -c1-8)" \
        "$(printf '%s' "$_gu_h" | cut -c9-12)" \
        "$(printf '%s' "$_gu_h" | cut -c14-16)" \
        "$(printf '%s' "$_gu_h" | cut -c18-20)" \
        "$(printf '%s' "$_gu_h" | cut -c21-32)"
}

gen_reality_keypair() {
    if [ ! -x "$SHOES_BIN" ]; then
        die "未找到可执行文件 ${SHOES_BIN}，无法生成 Reality 密钥对。"
    fi
    _rk_out=$("$SHOES_BIN" generate-reality-keypair 2>&1) || die "生成 Reality 密钥对失败: ${_rk_out}"
    REALITY_PRIV_KEY=$(printf '%s\n' "$_rk_out" | awk -F': ' '/REALITY private key:/ {print $2}' | tr -d '\r\n ')
    REALITY_PUB_KEY=$(printf '%s\n' "$_rk_out" | awk -F': ' '/REALITY public key:/ {print $2}' | tr -d '\r\n ')
    if [ -z "$REALITY_PRIV_KEY" ] || [ -z "$REALITY_PUB_KEY" ]; then
        die "解析 shoes generate-reality-keypair 输出失败:\n${_rk_out}"
    fi
}

# ---- 1. 系统与架构检测 ----
require_root() {
    if [ "$(id -u)" -ne 0 ]; then
        die "请使用 root 权限运行此脚本 (例如: sudo sh install.sh)。"
    fi
}

detect_os() {
    if [ ! -r /etc/os-release ]; then
        die "无法读取 /etc/os-release，当前脚本仅支持 Debian 与 Alpine Linux。"
    fi
    # 安全解析 /etc/os-release，不直接 source 以避免环境污染
    OS_ID=$(awk -F= '/^ID=/{gsub(/"/, "", $2); print tolower($2); exit}' /etc/os-release)
    _os_like=$(awk -F= '/^ID_LIKE=/{gsub(/"/, "", $2); print tolower($2); exit}' /etc/os-release)
    OS_PRETTY=$(awk -F= '/^PRETTY_NAME=/{gsub(/"/, "", $2); print $2; exit}' /etc/os-release)
    if [ -z "$OS_PRETTY" ]; then OS_PRETTY="$OS_ID"; fi

    case "$OS_ID" in
        alpine)
            OS_FAMILY="alpine"
            PKG_MGR="apk"
            INIT_SYS="openrc"
            ;;
        debian)
            OS_FAMILY="debian"
            PKG_MGR="apt"
            INIT_SYS="systemd"
            ;;
        *)
            case " $_os_like " in
                *" debian "*)
                    OS_FAMILY="debian"
                    PKG_MGR="apt"
                    INIT_SYS="systemd"
                    warn "检测到基于 Debian 的发行版 (${OS_PRETTY})，将按 Debian 流程继续。"
                    ;;
                *)
                    die "不支持的操作系统: ${OS_PRETTY} (ID=${OS_ID})。目前仅支持 Debian 与 Alpine。"
                    ;;
            esac
            ;;
    esac

    # 检查 init 系统是否可用
    if [ "$INIT_SYS" = "systemd" ] && [ ! -d /run/systemd/system ]; then
        warn "未检测到正在运行的 systemd (/run/systemd/system 不存在，可能处于容器中)。服务将仅写入单元文件，需要您手动启动或使用后台进程运行。"
    fi
    if [ "$INIT_SYS" = "openrc" ] && ! command -v rc-service >/dev/null 2>&1; then
        warn "未检测到 OpenRC (rc-service)，安装依赖后将尝试启用或回退提示手动启动。"
    fi
}

detect_arch() {
    ARCH_RAW="${1:-$(uname -m)}"
    _libc="$SHOES_LIBC"
    if [ "$OS_FAMILY" = "alpine" ]; then
        _libc="musl"
    fi

    case "$ARCH_RAW" in
        x86_64|amd64)
            ARCH_NORM="x86_64"
            if [ "$_libc" = "gnu" ] && [ "$OS_FAMILY" = "debian" ]; then
                TARGET_TRIPLE="x86_64-unknown-linux-gnu"
            else
                TARGET_TRIPLE="x86_64-unknown-linux-musl"
            fi
            ;;
        aarch64|arm64)
            ARCH_NORM="arm64"
            if [ "$_libc" = "gnu" ] && [ "$OS_FAMILY" = "debian" ]; then
                TARGET_TRIPLE="aarch64-unknown-linux-gnu"
            else
                TARGET_TRIPLE="aarch64-unknown-linux-musl"
            fi
            ;;
        armv7l|armv7|armhf)
            ARCH_NORM="armv7"
            if [ "$_libc" = "gnu" ] && [ "$OS_FAMILY" = "debian" ]; then
                TARGET_TRIPLE="armv7-unknown-linux-gnueabihf"
            else
                TARGET_TRIPLE="armv7-unknown-linux-musleabihf"
            fi
            ;;
        mips)
            # 区分大小端序 (部分小端序内核 uname -m 也返回 mips)
            _mips_le=0
            if [ -r /bin/sh ]; then
                _elf_hdr=$(od -An -N6 -tx1 /bin/sh 2>/dev/null | tr -d ' \t\r\n' || true)
                case "$_elf_hdr" in
                    7f454c46??01) _mips_le=1 ;;
                esac
            fi
            if [ "$_mips_le" -eq 1 ]; then
                ARCH_NORM="mipsel"
                TARGET_TRIPLE="mipsel-unknown-linux-musl"
                warn "检测到小端序 MIPS，选用 mipsel-unknown-linux-musl 静态包 (约 36 MiB，需 v0.4.0+)。"
            else
                ARCH_NORM="mips"
                TARGET_TRIPLE="mips-unknown-linux-musl"
                warn "检测到大端序 MIPS，选用 mips-unknown-linux-musl 静态包 (约 36 MiB)。"
            fi
            ;;
        mipsel|mipsle)
            ARCH_NORM="mipsel"
            TARGET_TRIPLE="mipsel-unknown-linux-musl"
            warn "选用小端序 MIPS32r2 静态包 mipsel-unknown-linux-musl (约 36 MiB，需 v0.4.0+)。"
            ;;
        *)
            die "不支持的 CPU 架构: ${ARCH_RAW}。支持的 Linux 架构: x86_64, aarch64(arm64), armv7l, mips, mipsel。"
            ;;
    esac
}

detect_bind_mode() {
    # 根据内核 IPv6 与 bindv6only 决定最稳妥的监听地址写法
    _v6_disabled=1
    if [ -r /proc/sys/net/ipv6/conf/all/disable_ipv6 ]; then
        _v6_disabled=$(cat /proc/sys/net/ipv6/conf/all/disable_ipv6 2>/dev/null || echo 1)
    fi
    if [ "$_v6_disabled" = "0" ]; then
        _v6_only=0
        if [ -r /proc/sys/net/ipv6/bindv6only ]; then
            _v6_only=$(cat /proc/sys/net/ipv6/bindv6only 2>/dev/null || echo 0)
        fi
        if [ "$_v6_only" = "1" ]; then
            BIND_MODE="split"
        else
            BIND_MODE="dual"
        fi
    else
        BIND_MODE="ipv4"
    fi
}

detect_public_ips() {
    info "正在探测 VPS 公网 IP..."
    PUBLIC_IPV4=""
    PUBLIC_IPV6=""

    for _url in "https://api.ipify.org" "https://ipv4.icanhazip.com" "https://ifconfig.me/ip"; do
        _ip=$(curl -4 -fsSL --max-time 5 "$_url" 2>/dev/null | tr -d ' \t\r\n' || true)
        if is_ipv4 "$_ip"; then
            PUBLIC_IPV4="$_ip"
            break
        fi
    done

    for _url in "https://api6.ipify.org" "https://ipv6.icanhazip.com"; do
        _ip=$(curl -6 -fsSL --max-time 5 "$_url" 2>/dev/null | tr -d ' \t\r\n' || true)
        if is_ipv6 "$_ip"; then
            PUBLIC_IPV6="$_ip"
            break
        fi
    done

    if [ -n "$PUBLIC_IPV4" ]; then
        DEFAULT_PUBLIC_IP="$PUBLIC_IPV4"
    elif [ -n "$PUBLIC_IPV6" ]; then
        DEFAULT_PUBLIC_IP="$PUBLIC_IPV6"
    else
        DEFAULT_PUBLIC_IP=""
        warn "未能自动探测到公网 IP，稍后请在连接地址处手动填写。"
    fi

    if [ -n "$PUBLIC_IPV4" ]; then
        ok "公网 IPv4: ${PUBLIC_IPV4}"
    fi
    if [ -n "$PUBLIC_IPV6" ]; then
        ok "公网 IPv6: ${PUBLIC_IPV6}"
    fi
    return 0
}

check_clock_hint() {
    _cur_yr=$(date -u +%Y 2>/dev/null || echo 1970)
    if [ "$_cur_yr" -lt 2024 ]; then
        warn "当前系统时间异常 ($(date -u))！shoes 会严格校验 TLS 证书有效期，且 Reality 允许最大 60 秒时间偏差，请尽快校准系统时间 (NTP)。"
    fi
}

# ---- 安装依赖与下载 shoes 二进制 ----
install_dependencies() {
    section "安装基础依赖 (${OS_FAMILY})"
    if [ "$PKG_MGR" = "apt" ]; then
        export DEBIAN_FRONTEND=noninteractive
        apt-get update -y >/dev/null
        apt-get install -y --no-install-recommends curl ca-certificates openssl tar gzip iproute2 >/dev/null
    elif [ "$PKG_MGR" = "apk" ]; then
        apk update >/dev/null
        apk add --no-cache curl ca-certificates openssl tar gzip iproute2 >/dev/null
    fi
    ok "基础依赖安装完成。"
}

resolve_release_tag() {
    if [ "$SHOES_VERSION" != "latest" ]; then
        printf '%s' "$SHOES_VERSION"
        return 0
    fi
    _api_url="https://api.github.com/repos/${SHOES_REPO}/releases/latest"
    _tag=$(curl -fsSL --max-time 15 "$_api_url" 2>/dev/null \
        | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1 || true)
    if [ -z "$_tag" ]; then
        # 回退通过 releases/latest 重定向解析 tag
        _final_url=$(curl -fsSLI -o /dev/null -w '%{url_effective}' --max-time 15 \
            "https://github.com/${SHOES_REPO}/releases/latest" 2>/dev/null || true)
        _tag=$(printf '%s' "$_final_url" | sed -n 's|.*/tag/\([^/?#]*\).*|\1|p')
    fi
    [ -n "$_tag" ] || die "无法获取 ${SHOES_REPO} 的最新 Release 版本，请检查网络或通过 SHOES_VERSION=v0.3.8 手动指定。"
    printf '%s' "$_tag"
}

install_shoes_binary() {
    section "下载并安装 shoes (${TARGET_TRIPLE})"
    _tag=$(resolve_release_tag)
    _asset="shoes-${TARGET_TRIPLE}.tar.gz"
    _base_url="https://github.com/${SHOES_REPO}/releases/download/${_tag}"
    _tmp_dir=$(mktemp -d)
    trap 'rm -rf "$_tmp_dir"' EXIT HUP INT TERM

    info "版本: ${_tag} | 仓库: ${SHOES_REPO}"
    info "下载归档: ${_base_url}/${_asset}"
    curl -fL --retry 3 --max-time 180 "${_base_url}/${_asset}" -o "${_tmp_dir}/${_asset}" \
        || die "下载 ${_asset} 失败。"

    info "校验 SHA256SUMS..."
    if curl -fsSL --retry 2 --max-time 30 "${_base_url}/SHA256SUMS" -o "${_tmp_dir}/SHA256SUMS" 2>/dev/null; then
        _expected=$(awk -v f="$_asset" '$2 == f || $2 == ("*" f) {print $1; exit}' "${_tmp_dir}/SHA256SUMS")
        if [ -n "$_expected" ]; then
            _actual=$(sha256sum "${_tmp_dir}/${_asset}" | awk '{print $1}')
            if [ "$_expected" != "$_actual" ]; then
                die "SHA256 校验失败! 期望: ${_expected}，实际: ${_actual}"
            fi
            ok "SHA256 校验通过 (${_actual})"
        else
            warn "SHA256SUMS 中未找到 ${_asset} 条目，跳过校验。"
        fi
    else
        warn "未找到 SHA256SUMS 文件，跳过校验。"
    fi

    tar -xzf "${_tmp_dir}/${_asset}" -C "${_tmp_dir}" || die "解压 ${_asset} 失败。"
    [ -f "${_tmp_dir}/shoes" ] || die "归档内未找到 shoes 二进制文件。"

    mkdir -p "$(dirname "$SHOES_BIN")" "$SHOES_CONF_DIR" "$SHOES_CERT_DIR" "$SHOES_STATE_DIR" "$SHOES_LOG_DIR" "$SHOES_DOC_DIR"
    cp -f "${_tmp_dir}/shoes" "${SHOES_BIN}.new"
    chmod 755 "${SHOES_BIN}.new"
    mv -f "${SHOES_BIN}.new" "$SHOES_BIN"

    # 保留许可证和第三方依赖声明 (遵循 shoes 分发要求)
    for _doc in LICENSE THIRD_PARTY_NOTICES.md; do
        if [ -f "${_tmp_dir}/${_doc}" ]; then
            cp -f "${_tmp_dir}/${_doc}" "${SHOES_DOC_DIR}/"
        fi
    done
    if [ -d "${_tmp_dir}/licenses" ]; then
        rm -rf "${SHOES_DOC_DIR}/licenses"
        cp -R "${_tmp_dir}/licenses" "${SHOES_DOC_DIR}/licenses"
    fi

    rm -rf "$_tmp_dir"
    trap - EXIT HUP INT TERM

    _ver=$("$SHOES_BIN" --version 2>&1) || die "无法运行 ${SHOES_BIN} --version，请确认系统架构与 libc 是否匹配。"
    ok "shoes 安装成功:"
    printf '%s\n' "$_ver"
}

# ---- 端口检测与分配工具 ----
port_in_use_os() {
    _piu_proto="$1" # tcp | udp
    _piu_port="$2"
    if command -v ss >/dev/null 2>&1; then
        if [ "$_piu_proto" = "tcp" ]; then
            if ss -H -ltn 2>/dev/null | awk '{print $4}' | grep -Eq "(:|\])${_piu_port}$"; then
                return 0
            fi
        else
            if ss -H -lun 2>/dev/null | awk '{print $4}' | grep -Eq "(:|\])${_piu_port}$"; then
                return 0
            fi
        fi
        return 1
    elif command -v netstat >/dev/null 2>&1; then
        if [ "$_piu_proto" = "tcp" ]; then
            if netstat -ltn 2>/dev/null | awk '{print $4}' | grep -Eq "(:|\])${_piu_port}$"; then
                return 0
            fi
        else
            if netstat -lun 2>/dev/null | awk '{print $4}' | grep -Eq "(:|\])${_piu_port}$"; then
                return 0
            fi
        fi
        return 1
    fi
    return 1
}

port_is_reserved() {
    _pir_proto="$1"
    _pir_port="$2"
    if [ "$_pir_proto" = "tcp" ]; then
        word_in_list "$_pir_port" "$USED_TCP_PORTS"
    else
        word_in_list "$_pir_port" "$USED_UDP_PORTS"
    fi
}

reserve_port() {
    _rp_proto="$1"
    _rp_port="$2"
    if [ "$_rp_proto" = "tcp" ]; then
        USED_TCP_PORTS="${USED_TCP_PORTS} ${_rp_port}"
    else
        USED_UDP_PORTS="${USED_UDP_PORTS} ${_rp_port}"
    fi
}

pick_random_port() {
    _prp_proto="$1"
    _prp_min="${2:-10000}"
    _prp_max="${3:-60000}"
    _prp_try=0
    while [ "$_prp_try" -lt 80 ]; do
        _prp_cand=$(rand_range "$_prp_min" "$_prp_max")
        if ! port_is_reserved "$_prp_proto" "$_prp_cand" && ! port_in_use_os "$_prp_proto" "$_prp_cand"; then
            printf '%s' "$_prp_cand"
            return 0
        fi
        _prp_try=$(( _prp_try + 1 ))
    done
    # 兜底仅避开脚本内已分配端口
    while :; do
        _prp_cand=$(rand_range "$_prp_min" "$_prp_max")
        if ! port_is_reserved "$_prp_proto" "$_prp_cand"; then
            printf '%s' "$_prp_cand"
            return 0
        fi
    done
}

pick_random_from_pool() {
    _pfp_proto="$1"
    _pfp_pool="$2"
    _pfp_avail=""
    _pfp_count=0
    for _pfp_p in $_pfp_pool; do
        if ! port_is_reserved "$_pfp_proto" "$_pfp_p" && ! port_in_use_os "$_pfp_proto" "$_pfp_p"; then
            _pfp_avail="${_pfp_avail} ${_pfp_p}"
            _pfp_count=$(( _pfp_count + 1 ))
        fi
    done
    if [ "$_pfp_count" -eq 0 ]; then
        # 仅排除脚本内部已分配端口
        for _pfp_p in $_pfp_pool; do
            if ! port_is_reserved "$_pfp_proto" "$_pfp_p"; then
                _pfp_avail="${_pfp_avail} ${_pfp_p}"
                _pfp_count=$(( _pfp_count + 1 ))
            fi
        done
    fi
    [ "$_pfp_count" -gt 0 ] || return 1
    _pfp_idx=$(rand_range 1 "$_pfp_count")
    _pfp_i=0
    for _pfp_p in $_pfp_avail; do
        _pfp_i=$(( _pfp_i + 1 ))
        if [ "$_pfp_i" -eq "$_pfp_idx" ]; then
            printf '%s' "$_pfp_p"
            return 0
        fi
    done
    return 1
}

prompt_port() {
    # 用法: prompt_port <标签> <tcp|udp> <输出变量名> [随机端口池] [推荐默认手动端口]
    _pp_label="$1"
    _pp_proto="$2"
    _pp_out="$3"
    _pp_pool="${4-}"
    _pp_suggest="${5-}"

    printf '\n'
    info "配置 [${_pp_label}] 监听端口 (${_pp_proto}):"
    if [ -n "$_pp_pool" ]; then
        printf '  1) 随机选择可用端口 (从 Cloudflare 支持端口池: %s)\n' "$_pp_pool"
    else
        printf '  1) 随机生成可用端口 (10000-60000)\n'
    fi
    printf '  2) 手动指定端口\n'

    while :; do
        ask "请选择端口方式 (1/2)" "1" _pp_mode
        case "$_pp_mode" in
            1)
                if [ -n "$_pp_pool" ]; then
                    _pp_chosen=$(pick_random_from_pool "$_pp_proto" "$_pp_pool" || true)
                    if [ -z "$_pp_chosen" ]; then
                        warn "Cloudflare 默认端口池已全部被占用，改用普通随机端口。"
                        _pp_chosen=$(pick_random_port "$_pp_proto")
                    fi
                else
                    _pp_chosen=$(pick_random_port "$_pp_proto")
                fi
                ok "已为 [${_pp_label}] 随机分配 ${_pp_proto} 端口: ${_pp_chosen}"
                reserve_port "$_pp_proto" "$_pp_chosen"
                eval "$_pp_out=\$_pp_chosen"
                return 0
                ;;
            2)
                while :; do
                    ask "请输入 [${_pp_label}] 的 ${_pp_proto} 端口 (1-65535)" "$_pp_suggest" _pp_manual
                    if ! is_valid_port "$_pp_manual"; then
                        warn "端口无效，请输入 1-65535 之间的整数。"
                        continue
                    fi
                    if port_is_reserved "$_pp_proto" "$_pp_manual"; then
                        warn "${_pp_proto} 端口 ${_pp_manual} 已被本次配置中的其他协议或 ACME 占用，请换一个端口。"
                        continue
                    fi
                    if port_in_use_os "$_pp_proto" "$_pp_manual"; then
                        warn "检测到本机 ${_pp_proto} 端口 ${_pp_manual} 当前正在被其他进程监听 (可能是旧版 shoes 或 Web 服务)。"
                        if ! ask_yn "仍要使用端口 ${_pp_manual} 吗？" "N"; then
                            continue
                        fi
                    fi
                    reserve_port "$_pp_proto" "$_pp_manual"
                    ok "已为 [${_pp_label}] 指定 ${_pp_proto} 端口: ${_pp_manual}"
                    eval "$_pp_out=\$_pp_manual"
                    return 0
                done
                ;;
            *)
                warn "无效选项，请输入 1 或 2。"
                ;;
        esac
    done
}

# ---- 2. 选择要启用的协议 ----
select_protocols() {
    section "步骤 1/4: 选择要部署的代理协议 (支持多选)"
    printf '  1) VLESS + WebSocket (走 Cloudflare CDN)\n'
    printf '  2) AnyTLS            (TLS 多路复用混淆, 直连 VPS; v2rayN 需用 sing-box 内核)\n'
    printf '  3) Hysteria2 (Hy2)   (QUIC/UDP 高速抗丢包, 直连 VPS)\n'
    printf '  4) VLESS + Reality   (XTLS-Vision + Reality, 无需域名证书, 直连 VPS)\n'
    printf '  5) 全部启用          (1 + 2 + 3 + 4)\n'
    printf '\n'
    info "示例: 输入 \"1 3 4\" 或 \"1,4\" 选择多个协议，或输入 \"5\" 全部启用。"

    while :; do
        ENABLE_VLESS_WS=0
        ENABLE_ANYTLS=0
        ENABLE_HY2=0
        ENABLE_REALITY=0

        ask "请选择协议编号" "4" _sp_raw
        _sp_clean=$(printf '%s' "$_sp_raw" | tr ',;/+' '    ' | tr 'ABCDEFGHIJKLMNOPQRSTUVWXYZ' 'abcdefghijklmnopqrstuvwxyz')
        _sp_valid=1
        for _tok in $_sp_clean; do
            case "$_tok" in
                1) ENABLE_VLESS_WS=1 ;;
                2) ENABLE_ANYTLS=1 ;;
                3) ENABLE_HY2=1 ;;
                4) ENABLE_REALITY=1 ;;
                5|all)
                    ENABLE_VLESS_WS=1
                    ENABLE_ANYTLS=1
                    ENABLE_HY2=1
                    ENABLE_REALITY=1
                    ;;
                *)
                    warn "未识别的选项: ${_tok}"
                    _sp_valid=0
                    ;;
            esac
        done
        if [ "$_sp_valid" -eq 1 ] && [ $(( ENABLE_VLESS_WS + ENABLE_ANYTLS + ENABLE_HY2 + ENABLE_REALITY )) -gt 0 ]; then
            break
        fi
        warn "请至少选择一个有效协议编号 (1-5)。"
    done

    # 若选中 VLESS+WS，提前确认回源是否使用 TLS (决定是否需要证书)
    if [ "$ENABLE_VLESS_WS" -eq 1 ]; then
        configure_vless_ws_mode
    fi

    recompute_needs_cert

    printf '\n'
    _sel_names=""
    if [ "$ENABLE_VLESS_WS" -eq 1 ]; then _sel_names="${_sel_names}VLESS+WS(CF) "; fi
    if [ "$ENABLE_ANYTLS" -eq 1 ];   then _sel_names="${_sel_names}AnyTLS "; fi
    if [ "$ENABLE_HY2" -eq 1 ];      then _sel_names="${_sel_names}Hysteria2 "; fi
    if [ "$ENABLE_REALITY" -eq 1 ];  then _sel_names="${_sel_names}VLESS+Reality "; fi
    ok "已选协议: ${_sel_names}"
}

# ---- 3. 证书配置 (严格依据 shoes certificate_source 文档) ----
fetch_acme_tos_url() {
    _fat_dir="$1"
    curl -fsSL --max-time 15 "$_fat_dir" 2>/dev/null \
        | sed -n 's/.*"termsOfService"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1 || true
}

verify_cert_key_pair() {
    _vck_cert="$1"
    _vck_key="$2"
    [ -r "$_vck_cert" ] || { err "证书文件不可读: ${_vck_cert}"; return 1; }
    [ -r "$_vck_key" ]  || { err "私钥文件不可读: ${_vck_key}"; return 1; }

    # shoes 限制单个 PEM 文件 <= 1 MiB
    _c_size=$(wc -c < "$_vck_cert" | tr -d ' ')
    _k_size=$(wc -c < "$_vck_key" | tr -d ' ')
    if [ "$_c_size" -gt 1048576 ] || [ "$_k_size" -gt 1048576 ]; then
        err "证书或私钥文件超过 shoes 允许的 1 MiB 上限。"
        return 1
    fi

    if command -v openssl >/dev/null 2>&1; then
        if ! openssl x509 -in "$_vck_cert" -noout >/dev/null 2>&1; then
            err "无效的 X.509 PEM 证书: ${_vck_cert}"
            return 1
        fi
        if ! openssl pkey -in "$_vck_key" -noout >/dev/null 2>&1; then
            err "无效的 PEM 私钥: ${_vck_key}"
            return 1
        fi
        _pub_cert=$(openssl x509 -in "$_vck_cert" -pubkey -noout 2>/dev/null || true)
        _pub_key=$(openssl pkey -in "$_vck_key" -pubout 2>/dev/null || true)
        if [ -n "$_pub_cert" ] && [ -n "$_pub_key" ] && [ "$_pub_cert" != "$_pub_key" ]; then
            err "证书与私钥不匹配！"
            return 1
        fi
        if ! openssl x509 -in "$_vck_cert" -checkend 0 -noout >/dev/null 2>&1; then
            err "证书已过期！shoes 会在启动时拒绝过期证书，请先续期后再配置。"
            return 1
        fi
    fi
    return 0
}

read_pem_from_user() {
    _rpu_label="$1"
    _rpu_dest="$2"
    _rpu_end_marker="$3"
    info "请粘贴 ${_rpu_label} 的完整 PEM 内容 (包含 -----BEGIN ...----- 和 ${_rpu_end_marker} 行)，粘贴结束后输入独立一行 EOF 回车:"
    _rpu_tmp="${_rpu_dest}.tmp"
    : > "$_rpu_tmp"
    while :; do
        read_line _rpu_line
        if [ "$_rpu_line" = "EOF" ]; then break; fi
        printf '%s\n' "$_rpu_line" >> "$_rpu_tmp"
    done
    if ! grep -q "BEGIN " "$_rpu_tmp"; then
        rm -f "$_rpu_tmp"
        err "未检测到有效的 PEM 内容。"
        return 1
    fi
    mv -f "$_rpu_tmp" "$_rpu_dest"
    return 0
}

generate_selfsigned_cert() {
    _gsc_sni="$1"
    _gsc_cert="$2"
    _gsc_key="$3"
    mkdir -p "$(dirname "$_gsc_cert")" "$(dirname "$_gsc_key")"

    # 使用 ECDSA P-256 + SHA-256 + SAN，完全满足 shoes 严格证书校验 (无 SHA-1 / 合规链)
    if openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
        -sha256 -days 3650 -nodes \
        -keyout "$_gsc_key" -out "$_gsc_cert" \
        -subj "/CN=${_gsc_sni}" \
        -addext "subjectAltName=DNS:${_gsc_sni}" >/dev/null 2>&1; then
        chmod 644 "$_gsc_cert"
        chmod 600 "$_gsc_key"
        return 0
    fi

    # 兼容不支持 -addext 的极旧版 OpenSSL
    _gsc_cfg=$(mktemp)
    cat > "$_gsc_cfg" <<EOF
[req]
distinguished_name = dn
x509_extensions = v3_ext
prompt = no
[dn]
CN = ${_gsc_sni}
[v3_ext]
subjectAltName = DNS:${_gsc_sni}
EOF
    if openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
        -sha256 -days 3650 -nodes \
        -keyout "$_gsc_key" -out "$_gsc_cert" \
        -config "$_gsc_cfg" >/dev/null 2>&1; then
        _gsc_rc=0
    else
        _gsc_rc=$?
    fi
    rm -f "$_gsc_cfg"
    [ "$_gsc_rc" -eq 0 ] || die "生成自签名证书失败。"
    chmod 644 "$_gsc_cert"
    chmod 600 "$_gsc_key"
}

configure_certificates() {
    section "步骤 2/4: 证书配置 (基于 shoes certificate_source)"
    if [ "$NEEDS_CERT" -eq 0 ]; then
        CERT_TYPE="none"
        ok "当前所选协议 (Reality / 明文 WS) 无需 TLS 证书，自动跳过证书配置。"
        return 0
    fi

    printf 'shoes 原生支持共享证书源 (certificate_source)，多协议复用同一证书并自动热更新:\n'
    printf '  1) 域名证书 - shoes 内置 ACME 自动申请 (Let'\''s Encrypt, 支持 HTTP-01 / TLS-ALPN-01)\n'
    printf '  2) 域名证书 - 手动填写已有证书路径或粘贴 PEM (支持 acme.sh / certbot / CF Origin CA / 通配符)\n'
    printf '  3) 自签名证书 - 自动生成 ECDSA P-256 证书 (无需域名; 直连协议将标记 insecure=1)\n'
    printf '\n'
    warn "提示: shoes 内置 ACME 不支持 DNS-01 和通配符域名 (*.example.com)；如需这两类请选 2。"

    while :; do
        ask "请选择证书类型 (1/2/3)" "1" _ct_choice
        case "$_ct_choice" in
            1)
                CERT_TYPE="acme"
                CERT_TRUST_DIRECT=1
                configure_cert_acme
                return 0
                ;;
            2)
                CERT_TYPE="files"
                configure_cert_files
                return 0
                ;;
            3)
                CERT_TYPE="selfsigned"
                CERT_TRUST_DIRECT=0
                configure_cert_selfsigned
                return 0
                ;;
            *)
                warn "无效选项，请输入 1、2 或 3。"
                ;;
        esac
    done
}

configure_cert_acme() {
    while :; do
        ask "请填写用于申请 ACME 证书的域名 (例如: node.example.com，不可带 *)" "" _raw_dom
        _raw_dom=$(to_lower "$(trim_ws "$_raw_dom")")
        if is_valid_domain "$_raw_dom"; then
            CERT_DOMAIN="$_raw_dom"
            ACME_DOMAINS="$_raw_dom"
            break
        fi
        warn "域名格式无效，请填写合法的小写 ASCII 域名 (不含通配符和 IP)。"
    done

    ask "请输入 ACME 联系邮箱 (可选，留空跳过)" "" _raw_email
    ACME_EMAIL=$(trim_ws "$_raw_email")

    printf '\n'
    printf '  1) Let'\''s Encrypt 正式环境 (推荐)\n'
    printf '  2) Let'\''s Encrypt 测试环境 Staging (用于调试，证书不受客户端信任)\n'
    ask "请选择 ACME CA 环境 (1/2)" "1" _acme_env
    if [ "$_acme_env" = "2" ]; then
        ACME_DIR_URL="https://acme-staging-v02.api.letsencrypt.org/directory"
        ACME_ENV_TAG="staging"
        CERT_TRUST_DIRECT=0
    else
        ACME_DIR_URL="https://acme-v02.api.letsencrypt.org/directory"
        ACME_ENV_TAG="prod"
        CERT_TRUST_DIRECT=1
    fi

    # 按 shoes 要求，实时获取 CA 目录中的 meta.termsOfService 并由用户明确确认
    info "正在从 ACME 目录获取最新服务条款 URL..."
    ACME_TOS_URL=$(fetch_acme_tos_url "$ACME_DIR_URL")
    if [ -n "$ACME_TOS_URL" ]; then
        info "CA 服务条款 URL: ${ACME_TOS_URL}"
        if ! ask_yn "您是否已阅读并同意上述 CA 服务条款 (shoes ACME 要求显式接受)？" "Y"; then
            die "未同意 ACME 服务条款，已中止配置。"
        fi
    else
        warn "无法自动获取 meta.termsOfService，请手动填写或检查网络连接。"
        ask "请输入 CA termsOfService URL (若私有 CA 无条款可留空)" "" ACME_TOS_URL
    fi

    # 验证方式选择
    _has_tcp_tls=0
    if [ "$ENABLE_ANYTLS" -eq 1 ] || { [ "$ENABLE_VLESS_WS" -eq 1 ] && [ "$VLESS_WS_ORIGIN_TLS" -eq 1 ]; }; then
        _has_tcp_tls=1
    fi

    printf '\n'
    printf '选择 ACME 域名所有权验证方式:\n'
    printf '  1) HTTP-01 (推荐，独立监听 TCP 端口，支持含纯 UDP Hysteria2 在内的所有协议；需公网 TCP 80 可达)\n'
    if [ "$_has_tcp_tls" -eq 1 ]; then
        printf '  2) TLS-ALPN-01 (复用 shoes 的 TCP 443 TLS 监听；域名不可开启 CF 橙云代理)\n'
    fi
    while :; do
        ask "请选择验证方式" "1" _ch_choice
        case "$_ch_choice" in
            1)
                ACME_CHALLENGE="http01"
                ask "请输入 HTTP-01 监听端口 (公网 80 需直达或转发至此端口)" "80" ACME_HTTP_PORT
                while ! is_valid_port "$ACME_HTTP_PORT"; do
                    warn "端口无效，请输入 1-65535。"
                    ask "请输入 HTTP-01 监听端口" "80" ACME_HTTP_PORT
                done
                if port_in_use_os "tcp" "$ACME_HTTP_PORT"; then
                    warn "检测到 TCP 端口 ${ACME_HTTP_PORT} 当前已被占用！请确保启动 shoes 前释放该端口，否则 ACME HTTP-01 会绑定失败。"
                fi
                reserve_port "tcp" "$ACME_HTTP_PORT"
                break
                ;;
            2)
                if [ "$_has_tcp_tls" -ne 1 ]; then
                    warn "TLS-ALPN-01 需要至少一个外层 TCP TLS 协议 (AnyTLS 或 WSS)，当前不满足条件，请选择 1。"
                    continue
                fi
                ACME_CHALLENGE="tls_alpn01"
                warn "提示: 使用 TLS-ALPN-01 时，请务必把其中一个 TCP TLS 协议端口指定为 443，且域名不要开启 CF 橙云代理。"
                break
                ;;
            *)
                warn "无效选项。"
                ;;
        esac
    done

    ACME_STATE_DIR="${SHOES_STATE_DIR}/acme/${ACME_ENV_TAG}-${CERT_DOMAIN}"
    mkdir -p "$ACME_STATE_DIR"
    chmod 700 "$ACME_STATE_DIR"
    ok "已配置内置 ACME (${ACME_ENV_TAG}, ${ACME_CHALLENGE})，状态目录: ${ACME_STATE_DIR}"
}

configure_cert_files() {
    while :; do
        ask "请填写证书对应的域名 / SNI (例如: vpn.example.com)" "" _raw_dom
        _raw_dom=$(to_lower "$(trim_ws "$_raw_dom")")
        if is_valid_domain "$_raw_dom"; then
            CERT_DOMAIN="$_raw_dom"
            break
        fi
        warn "域名格式无效，请填写合法域名 (泛域名证书请填写具体使用的子域名，如 node.example.com)。"
    done

    printf '\n'
    printf '  1) 填写 VPS 上已有的证书与私钥文件路径 (支持外部 acme.sh / certbot 自动续期并热更新)\n'
    printf '  2) 直接在终端粘贴 PEM 证书与私钥内容 (适合 Cloudflare Origin CA 或面板导出的证书)\n'
    while :; do
        ask "请选择证书提供方式 (1/2)" "1" _cf_mode
        case "$_cf_mode" in
            1)
                while :; do
                    ask "请输入完整证书链文件路径 (fullchain.pem)" "" CERT_PATH
                    ask "请输入私钥文件路径 (privkey.pem)" "" KEY_PATH
                    if verify_cert_key_pair "$CERT_PATH" "$KEY_PATH"; then
                        ok "证书与私钥校验通过！"
                        break
                    fi
                    warn "请修正文件路径或修复证书后重试。"
                done
                break
                ;;
            2)
                mkdir -p "$SHOES_CERT_DIR"
                CERT_PATH="${SHOES_CERT_DIR}/fullchain.pem"
                KEY_PATH="${SHOES_CERT_DIR}/privkey.pem"
                while :; do
                    if read_pem_from_user "证书链 (fullchain)" "$CERT_PATH" "-----END CERTIFICATE-----" \
                        && read_pem_from_user "私钥 (privkey)" "$KEY_PATH" "-----END PRIVATE KEY-----"; then
                        chmod 644 "$CERT_PATH"
                        chmod 600 "$KEY_PATH"
                        if verify_cert_key_pair "$CERT_PATH" "$KEY_PATH"; then
                            ok "证书已保存至 ${CERT_PATH} 与 ${KEY_PATH}，校验通过！"
                            break
                        fi
                    fi
                    warn "请重新粘贴有效的证书和私钥。"
                done
                break
                ;;
            *)
                warn "请输入 1 或 2。"
                ;;
        esac
    done

    if ask_yn "该证书是否为 Cloudflare Origin CA 证书或其他非公共 CA 证书 (直连客户端需跳过证书验证)？" "N"; then
        CERT_TRUST_DIRECT=0
    else
        CERT_TRUST_DIRECT=1
    fi
}

configure_cert_selfsigned() {
    while :; do
        ask "请填写自签名证书的伪装域名 (SNI)" "www.bing.com" _ss_sni
        _ss_sni=$(to_lower "$(trim_ws "$_ss_sni")")
        if is_valid_domain "$_ss_sni"; then
            CERT_DOMAIN="$_ss_sni"
            break
        fi
        warn "域名格式无效，请填写合法域名。"
    done

    CERT_PATH="${SHOES_CERT_DIR}/selfsigned.crt"
    KEY_PATH="${SHOES_CERT_DIR}/selfsigned.key"
    info "正在生成 ECDSA P-256 自签名证书 (SNI=${CERT_DOMAIN})..."
    generate_selfsigned_cert "$CERT_DOMAIN" "$CERT_PATH" "$KEY_PATH"
    ok "自签名证书已生成: ${CERT_PATH}"
}

# ---- 4. 各协议参数与端口配置 ----
prompt_direct_host() {
    _pdh_label="$1"
    _pdh_out="$2"
    _pdh_allow_cert_dom="${3:-1}"

    _pdh_default="$DEFAULT_PUBLIC_IP"
    # 如果证书域名受信任且与 CF 代理域名不同，可默认推荐证书域名
    if [ "$_pdh_allow_cert_dom" = "1" ] && [ "$CERT_TRUST_DIRECT" -eq 1 ] && [ -n "$CERT_DOMAIN" ]; then
        if [ "$ENABLE_VLESS_WS" -eq 0 ] || [ "$CERT_DOMAIN" != "$VLESS_WS_DOMAIN" ]; then
            _pdh_default="$CERT_DOMAIN"
        fi
    fi

    if [ "$ENABLE_VLESS_WS" -eq 1 ] && [ -n "$VLESS_WS_DOMAIN" ] && [ "$CERT_DOMAIN" = "$VLESS_WS_DOMAIN" ]; then
        warn "[${_pdh_label}] 无法走 Cloudflare 橙云代理！若 ${VLESS_WS_DOMAIN} 已开启 CF 橙云，请在此处使用 VPS 公网 IP (${DEFAULT_PUBLIC_IP}) 或单独的灰云直连域名 (SNI 仍会自动填 ${CERT_DOMAIN} 以通过证书校验)。"
    fi

    while :; do
        ask "请输入 [${_pdh_label}] 在订阅链接中的连接地址 (VPS 公网 IP 或未开橙云的直连域名)" "$_pdh_default" _pdh_val
        _pdh_val=$(trim_ws "$_pdh_val")
        if [ -n "$_pdh_val" ]; then
            eval "$_pdh_out=\$_pdh_val"
            return 0
        fi
        warn "连接地址不能为空。"
    done
}

configure_vless_ws_mode() {
    printf '\n'
    info "VLESS + WS (Cloudflare) 回源加密模式:"
    printf '  1) WSS (TLS 回源, 推荐) - 适配 CF SSL/TLS: Full(自签) 或 Full Strict(域名证书)\n'
    printf '  2) WS  (明文 HTTP 回源)  - 无需证书, 适配 CF SSL/TLS: Flexible 或纯 HTTP 端口\n'
    while :; do
        ask "请选择 VLESS + WS 回源模式 (1/2)" "1" _ws_tls_mode
        case "$_ws_tls_mode" in
            1) VLESS_WS_ORIGIN_TLS=1; VLESS_WS_EDGE_TLS=1; break ;;
            2)
                VLESS_WS_ORIGIN_TLS=0
                if ask_yn "v2rayN 客户端连接 Cloudflare 边缘时使用 HTTPS/TLS (443 等, 对应 CF Flexible) 吗？(选 n 则使用明文 HTTP 端口)" "Y"; then
                    VLESS_WS_EDGE_TLS=1
                else
                    VLESS_WS_EDGE_TLS=0
                fi
                break
                ;;
            *) warn "请输入 1 或 2。" ;;
        esac
    done
    return 0
}

configure_vless_ws_port_only() {
    if [ "$VLESS_WS_ORIGIN_TLS" -eq 1 ]; then
        _cf_pool="$CF_HTTPS_PORTS"
        _cf_def_port="${VLESS_WS_PORT:-8443}"
        if [ "$ACME_CHALLENGE" = "tls_alpn01" ] && [ -z "$VLESS_WS_PORT" ]; then
            _cf_def_port="443"
        fi
    else
        _cf_pool="$CF_HTTP_PORTS"
        _cf_def_port="${VLESS_WS_PORT:-8080}"
    fi

    prompt_port "VLESS+WS(CF)" "tcp" VLESS_WS_PORT "$_cf_pool" "$_cf_def_port"

    # 计算客户端连接 CF 边缘端口
    if [ "$VLESS_WS_ORIGIN_TLS" -eq 0 ] && [ "$VLESS_WS_EDGE_TLS" -eq 1 ]; then
        ask "请输入客户端连接 Cloudflare 的外部 HTTPS 端口 (Flexible 模式通常为 443)" "${VLESS_WS_EDGE_PORT:-443}" VLESS_WS_EDGE_PORT
        while ! is_valid_port "$VLESS_WS_EDGE_PORT"; do
            ask "端口无效，请重新输入 (如 443)" "443" VLESS_WS_EDGE_PORT
        done
    elif word_in_list "$VLESS_WS_PORT" "$_cf_pool"; then
        VLESS_WS_EDGE_PORT="$VLESS_WS_PORT"
    else
        warn "端口 ${VLESS_WS_PORT} 不在 Cloudflare 免费版原生代理端口列表 (${_cf_pool}) 中！"
        warn "请在 Cloudflare 控制台配置 Origin Rule，将外部边缘端口转发至源站端口 ${VLESS_WS_PORT}。"
        _edge_def="443"
        if [ "$VLESS_WS_EDGE_TLS" -eq 0 ]; then
            _edge_def="80"
        fi
        ask "请输入订阅链接中客户端连接 Cloudflare 的外部端口" "$_edge_def" VLESS_WS_EDGE_PORT
        while ! is_valid_port "$VLESS_WS_EDGE_PORT"; do
            ask "端口无效，请重新输入" "$_edge_def" VLESS_WS_EDGE_PORT
        done
    fi
    return 0
}

configure_single_vless_ws() {
    _skip_port="${1:-0}"
    printf '\n'
    info ">>> 配置协议: VLESS + WebSocket (Cloudflare CDN)"
    _ws_dom_default="$VLESS_WS_DOMAIN"
    if [ -z "$_ws_dom_default" ]; then
        if [ "$CERT_TYPE" = "acme" ] || [ "$CERT_TYPE" = "files" ]; then
            _ws_dom_default="$CERT_DOMAIN"
        fi
    fi
    while :; do
        ask "请输入绑定到 Cloudflare CDN 的域名 (Host / SNI，例如: ws.example.com)" "$_ws_dom_default" _ws_dom
        _ws_dom=$(to_lower "$(trim_ws "$_ws_dom")")
        if is_valid_domain "$_ws_dom"; then
            VLESS_WS_DOMAIN="$_ws_dom"
            break
        fi
        warn "请输入合法域名。"
    done

    # 若采用内置 ACME 且 CF 域名与主证书域名不同，询问是否纳入多域名 SAN
    if [ "$CERT_TYPE" = "acme" ] && [ "$VLESS_WS_ORIGIN_TLS" -eq 1 ] && [ "$VLESS_WS_DOMAIN" != "$CERT_DOMAIN" ] && ! word_in_list "$VLESS_WS_DOMAIN" "$ACME_DOMAINS"; then
        warn "检测到 CF 域名 (${VLESS_WS_DOMAIN}) 与 ACME 证书域名 (${CERT_DOMAIN}) 不同。"
        if ask_yn "是否将 ${VLESS_WS_DOMAIN} 也加入同一份 ACME 证书域名列表？(需该域名 HTTP-01 可达；选 n 则在 CF 端需用 Full 非严格模式)" "N"; then
            ACME_DOMAINS="${ACME_DOMAINS} ${VLESS_WS_DOMAIN}"
        fi
    fi

    _cf_ip_def=""
    if [ -n "$VLESS_WS_CONNECT_HOST" ] && [ "$VLESS_WS_CONNECT_HOST" != "$VLESS_WS_DOMAIN" ]; then
        _cf_ip_def="$VLESS_WS_CONNECT_HOST"
    fi
    ask "可选: Cloudflare 优选 IP 或优选域名 (留空则直接连接 ${VLESS_WS_DOMAIN})" "$_cf_ip_def" _ws_cf_ip
    _ws_cf_ip=$(trim_ws "$_ws_cf_ip")
    if [ -n "$_ws_cf_ip" ]; then
        VLESS_WS_CONNECT_HOST="$_ws_cf_ip"
    else
        VLESS_WS_CONNECT_HOST="$VLESS_WS_DOMAIN"
    fi

    _def_path="$VLESS_WS_PATH"
    if [ -z "$_def_path" ]; then
        _def_path="/ws-$(rand_hex 4)"
    fi
    ask "请输入 WebSocket 路径 (必须以 / 开头)" "$_def_path" VLESS_WS_PATH
    case "$VLESS_WS_PATH" in
        /*) ;;
        *)  VLESS_WS_PATH="/${VLESS_WS_PATH}" ;;
    esac

    if [ "$_skip_port" -eq 0 ]; then
        configure_vless_ws_port_only
    fi

    _def_uuid="$VLESS_WS_UUID"
    if [ -z "$_def_uuid" ]; then
        _def_uuid=$(gen_uuid)
    fi
    ask "请输入 VLESS+WS 用户 UUID (回车使用默认)" "$_def_uuid" VLESS_WS_UUID
    return 0
}

configure_single_anytls() {
    _skip_port="${1:-0}"
    printf '\n'
    info ">>> 配置协议: AnyTLS (基于 TLS，直连 VPS)"
    if [ "$_skip_port" -eq 0 ]; then
        _any_suggest="$ANYTLS_PORT"
        if [ -z "$_any_suggest" ] && [ "$ACME_CHALLENGE" = "tls_alpn01" ] && ! port_is_reserved "tcp" "443"; then
            _any_suggest="443"
        fi
        prompt_port "AnyTLS" "tcp" ANYTLS_PORT "" "$_any_suggest"
    fi
    _def_any_pw="$ANYTLS_PASSWORD"
    if [ -z "$_def_any_pw" ]; then
        _def_any_pw=$(rand_password 24)
    fi
    ask "请输入 AnyTLS 连接密码 (回车使用默认)" "$_def_any_pw" ANYTLS_PASSWORD
    prompt_direct_host "AnyTLS" ANYTLS_CONNECT_HOST 1
    return 0
}

configure_single_hysteria2() {
    _skip_port="${1:-0}"
    printf '\n'
    info ">>> 配置协议: Hysteria2 (QUIC/UDP，直连 VPS)"
    info "提示: Hysteria2 使用 UDP，可与 TCP 协议使用相同端口号，也可独立随机/指定。"
    if [ "$_skip_port" -eq 0 ]; then
        prompt_port "Hysteria2" "udp" HY2_PORT "" "$HY2_PORT"
    fi
    _def_hy2_pw="$HY2_PASSWORD"
    if [ -z "$_def_hy2_pw" ]; then
        _def_hy2_pw=$(rand_password 24)
    fi
    ask "请输入 Hysteria2 连接密码 (回车使用默认)" "$_def_hy2_pw" HY2_PASSWORD
    prompt_direct_host "Hysteria2" HY2_CONNECT_HOST 1
    return 0
}

configure_single_reality() {
    _skip_port="${1:-0}"
    printf '\n'
    info ">>> 配置协议: VLESS + Reality (无需域名和证书，直连 VPS)"
    if [ "$_skip_port" -eq 0 ]; then
        _real_suggest="$REALITY_PORT"
        if [ -z "$_real_suggest" ] && ! port_is_reserved "tcp" "443" && ! port_in_use_os "tcp" "443"; then
            _real_suggest="443"
        fi
        prompt_port "VLESS+Reality" "tcp" REALITY_PORT "" "$_real_suggest"
    fi

    printf '常见 TLS 1.3 + X25519/MLKEM768 伪装目标参考:\n'
    printf '  www.microsoft.com | learn.microsoft.com | www.apple.com | addons.mozilla.org | www.cloudflare.com\n'
    while :; do
        ask "请输入 Reality 伪装目标域名 (SNI / dest 主机)" "${REALITY_SNI:-www.microsoft.com}" _rsni
        _rsni=$(to_lower "$(trim_ws "$_rsni")")
        if is_valid_domain "$_rsni"; then
            REALITY_SNI="$_rsni"
            REALITY_DEST="${_rsni}:443"
            break
        fi
        warn "请输入合法域名 (无需带 :443)。"
    done

    _vis_def="Y"
    if [ "$REALITY_VISION" -eq 0 ]; then _vis_def="N"; fi
    if ask_yn "是否启用 XTLS-Vision 流控 (推荐，对应客户端 flow=xtls-rprx-vision)？" "$_vis_def"; then
        REALITY_VISION=1
    else
        REALITY_VISION=0
    fi

    if [ -z "$REALITY_PRIV_KEY" ] || [ -z "$REALITY_PUB_KEY" ]; then
        gen_reality_keypair
        REALITY_SHORT_ID=$(rand_hex 8)
        ok "已自动生成 Reality X25519 密钥对与 ShortID (${REALITY_SHORT_ID})。"
    else
        if ask_yn "是否重新生成 Reality X25519 密钥对与 ShortID (选 n 保留现有密钥)？" "N"; then
            gen_reality_keypair
            REALITY_SHORT_ID=$(rand_hex 8)
            ok "已重新生成 Reality X25519 密钥对与 ShortID (${REALITY_SHORT_ID})。"
        fi
    fi

    _def_r_uuid="$REALITY_UUID"
    if [ -z "$_def_r_uuid" ]; then
        _def_r_uuid=$(gen_uuid)
    fi
    ask "请输入 VLESS+Reality 用户 UUID (回车使用默认)" "$_def_r_uuid" REALITY_UUID
    prompt_direct_host "VLESS+Reality" REALITY_CONNECT_HOST 0
    return 0
}

configure_protocols() {
    section "步骤 3/4: 配置各协议参数与开放端口"

    if [ "$ENABLE_VLESS_WS" -eq 1 ]; then
        configure_single_vless_ws 0
    fi
    if [ "$ENABLE_ANYTLS" -eq 1 ]; then
        configure_single_anytls 0
    fi
    if [ "$ENABLE_HY2" -eq 1 ]; then
        configure_single_hysteria2 0
    fi
    if [ "$ENABLE_REALITY" -eq 1 ]; then
        configure_single_reality 0
    fi

    # 校验 TLS-ALPN-01 是否确实存在监听在 443 的外层 TLS 节点
    if [ "$CERT_TYPE" = "acme" ] && [ "$ACME_CHALLENGE" = "tls_alpn01" ]; then
        _has_443=0
        if [ "$ENABLE_VLESS_WS" -eq 1 ] && [ "$VLESS_WS_ORIGIN_TLS" -eq 1 ] && [ "$VLESS_WS_PORT" = "443" ]; then
            _has_443=1
        fi
        if [ "$ENABLE_ANYTLS" -eq 1 ] && [ "$ANYTLS_PORT" = "443" ]; then
            _has_443=1
        fi
        if [ "$_has_443" -eq 0 ]; then
            warn "您选择了 ACME TLS-ALPN-01，但没有任何 TCP TLS 协议监听在 443 端口。请确保您已将公网 TCP 443 转发至对应的 shoes TLS 端口！"
        fi
    fi

    printf '\n'
    _def_prefix=$(hostname -s 2>/dev/null || echo "shoes")
    ask "请输入 v2rayN 节点名称前缀" "$_def_prefix" NODE_PREFIX
    NODE_PREFIX=$(trim_ws "$NODE_PREFIX")
    if [ -z "$NODE_PREFIX" ]; then
        NODE_PREFIX="shoes"
    fi
    return 0
}

# ---- 5. 生成 shoes config.yaml ----
emit_yaml_bind() {
    _eyb_port="$1"
    case "$BIND_MODE" in
        dual)
            printf '  address: "[::]:%s"\n' "$_eyb_port"
            ;;
        split)
            printf '  addresses:\n'
            printf '    - "0.0.0.0:%s"\n' "$_eyb_port"
            printf '    - "[::]:%s"\n' "$_eyb_port"
            ;;
        *)
            printf '  address: "0.0.0.0:%s"\n' "$_eyb_port"
            ;;
    esac
}

emit_yaml_acme_listen() {
    _eyal_port="$1"
    case "$BIND_MODE" in
        dual)
            printf '    listen: ["[::]:%s"]\n' "$_eyal_port"
            ;;
        split)
            printf '    listen: ["0.0.0.0:%s", "[::]:%s"]\n' "$_eyal_port" "$_eyal_port"
            ;;
        *)
            printf '    listen: ["0.0.0.0:%s"]\n' "$_eyal_port"
            ;;
    esac
}

generate_config_yaml() {
    _out_file="$1"
    {
        printf '# Generated by shoes VPS setup script (%s)\n' "$(date -u '+%Y-%m-%d %H:%M:%S UTC' 2>/dev/null || echo 'auto')"
        printf '# Validated against shoes YAML schema (deny_unknown_fields)\n\n'

        # 1) Global settings
        if [ "$ENABLE_HY2" -eq 1 ]; then
            printf '%s\n' '- global_settings:'
            printf '%s\n\n' '    quic_socket_buffer: 8388608'
        fi

        # 2) Shared certificate source
        if [ "$NEEDS_CERT" -eq 1 ]; then
            printf '%s\n' '- certificate_source: "main_cert"'
            if [ "$CERT_TYPE" = "acme" ]; then
                printf '  type: acme\n'
                printf '  domains:\n'
                for _d in $ACME_DOMAINS; do
                    printf '    - %s\n' "$(yaml_quote "$_d")"
                done
                printf '  directory_url: %s\n' "$(yaml_quote "$ACME_DIR_URL")"
                printf '  state_dir: %s\n' "$(yaml_quote "$ACME_STATE_DIR")"
                if [ -n "$ACME_TOS_URL" ]; then
                    printf '  terms_of_service: %s\n' "$(yaml_quote "$ACME_TOS_URL")"
                fi
                if [ -n "$ACME_EMAIL" ]; then
                    printf '  contacts:\n'
                    printf '    - %s\n' "$(yaml_quote "mailto:${ACME_EMAIL}")"
                fi
                printf '  challenge:\n'
                if [ "$ACME_CHALLENGE" = "http01" ]; then
                    printf '    type: http01\n'
                    emit_yaml_acme_listen "$ACME_HTTP_PORT"
                else
                    printf '    type: tls_alpn01\n'
                fi
            else
                printf '  type: files\n'
                printf '  cert: %s\n' "$(yaml_quote "$CERT_PATH")"
                printf '  key: %s\n' "$(yaml_quote "$KEY_PATH")"
            fi
            printf '\n'
        fi

        # 3) VLESS + WebSocket (CF)
        if [ "$ENABLE_VLESS_WS" -eq 1 ]; then
            printf '%s\n' '- name: "vless-ws-cf"'
            emit_yaml_bind "$VLESS_WS_PORT"
            printf '  tcp_settings:\n'
            printf '    no_delay: true\n'
            printf '  protocol:\n'
            if [ "$VLESS_WS_ORIGIN_TLS" -eq 1 ]; then
                printf '    type: tls\n'
                if [ "$CERT_TYPE" = "acme" ] && word_in_list "$VLESS_WS_DOMAIN" "$ACME_DOMAINS"; then
                    printf '    tls_targets:\n'
                    printf '      %s:\n' "$(yaml_quote "$VLESS_WS_DOMAIN")"
                    printf '        certificate_source: "main_cert"\n'
                    printf '        alpn_protocols: ["http/1.1"]\n'
                    printf '        protocol:\n'
                    printf '          type: websocket\n'
                    printf '          targets:\n'
                    printf '            - matching_path: %s\n' "$(yaml_quote "$VLESS_WS_PATH")"
                    printf '              protocol:\n'
                    printf '                type: vless\n'
                    printf '                user_id: %s\n' "$(yaml_quote "$VLESS_WS_UUID")"
                    printf '                udp_enabled: true\n'
                else
                    printf '    default_tls_target:\n'
                    printf '      certificate_source: "main_cert"\n'
                    printf '      alpn_protocols: ["http/1.1"]\n'
                    printf '      protocol:\n'
                    printf '        type: websocket\n'
                    printf '        targets:\n'
                    printf '          - matching_path: %s\n' "$(yaml_quote "$VLESS_WS_PATH")"
                    printf '            protocol:\n'
                    printf '              type: vless\n'
                    printf '              user_id: %s\n' "$(yaml_quote "$VLESS_WS_UUID")"
                    printf '              udp_enabled: true\n'
                fi
            else
                printf '    type: websocket\n'
                printf '    targets:\n'
                printf '      - matching_path: %s\n' "$(yaml_quote "$VLESS_WS_PATH")"
                printf '        protocol:\n'
                printf '          type: vless\n'
                printf '          user_id: %s\n' "$(yaml_quote "$VLESS_WS_UUID")"
                printf '          udp_enabled: true\n'
            fi
            printf '\n'
        fi

        # 4) AnyTLS
        if [ "$ENABLE_ANYTLS" -eq 1 ]; then
            printf '%s\n' '- name: "anytls"'
            emit_yaml_bind "$ANYTLS_PORT"
            printf '  tcp_settings:\n'
            printf '    no_delay: true\n'
            printf '  protocol:\n'
            printf '    type: tls\n'
            if [ "$CERT_TYPE" = "acme" ]; then
                printf '    tls_targets:\n'
                printf '      %s:\n' "$(yaml_quote "$CERT_DOMAIN")"
                printf '        certificate_source: "main_cert"\n'
                printf '        protocol:\n'
                printf '          type: anytls\n'
                printf '          users:\n'
                printf '            - name: "default"\n'
                printf '              password: %s\n' "$(yaml_quote "$ANYTLS_PASSWORD")"
                printf '          udp_enabled: true\n'
            else
                printf '    default_tls_target:\n'
                printf '      certificate_source: "main_cert"\n'
                printf '      protocol:\n'
                printf '        type: anytls\n'
                printf '        users:\n'
                printf '          - name: "default"\n'
                printf '            password: %s\n' "$(yaml_quote "$ANYTLS_PASSWORD")"
                printf '        udp_enabled: true\n'
            fi
            printf '\n'
        fi

        # 5) Hysteria2
        if [ "$ENABLE_HY2" -eq 1 ]; then
            printf '%s\n' '- name: "hysteria2"'
            emit_yaml_bind "$HY2_PORT"
            printf '  transport: quic\n'
            printf '  quic_settings:\n'
            printf '    certificate_source: "main_cert"\n'
            printf '    alpn_protocols: ["h3"]\n'
            printf '  protocol:\n'
            printf '    type: hysteria2\n'
            printf '    password: %s\n' "$(yaml_quote "$HY2_PASSWORD")"
            printf '    udp_enabled: true\n\n'
        fi

        # 6) VLESS + Reality (+ Vision)
        if [ "$ENABLE_REALITY" -eq 1 ]; then
            printf '%s\n' '- name: "vless-reality"'
            emit_yaml_bind "$REALITY_PORT"
            printf '  tcp_settings:\n'
            printf '    no_delay: true\n'
            printf '  protocol:\n'
            printf '    type: tls\n'
            printf '    reality_targets:\n'
            printf '      %s:\n' "$(yaml_quote "$REALITY_SNI")"
            printf '        private_key: %s\n' "$(yaml_quote "$REALITY_PRIV_KEY")"
            printf '        short_ids:\n'
            printf '          - %s\n' "$(yaml_quote "$REALITY_SHORT_ID")"
            printf '        dest: %s\n' "$(yaml_quote "$REALITY_DEST")"
            printf '        max_time_diff: 60000\n'
            if [ "$REALITY_VISION" -eq 1 ]; then
                printf '        vision: true\n'
            else
                printf '        vision: false\n'
            fi
            printf '        protocol:\n'
            printf '          type: vless\n'
            printf '          user_id: %s\n' "$(yaml_quote "$REALITY_UUID")"
            printf '          udp_enabled: true\n\n'
        fi
    } > "$_out_file"
}

write_and_validate_config() {
    section "步骤 4/4: 写入配置、校验并启动服务"
    mkdir -p "$SHOES_CONF_DIR" "$SHOES_LOG_DIR"
    _cand="${SHOES_CONF_FILE}.candidate"
    generate_config_yaml "$_cand"
    chmod 600 "$_cand"

    info "正在使用 shoes check 校验生成的配置文件..."
    if ! "$SHOES_BIN" check "$_cand"; then
        err "配置校验失败！候选文件保留在 ${_cand} 供排查，原配置未被覆盖。"
        exit 1
    fi
    ok "shoes check 配置校验通过！"

    if [ -f "$SHOES_CONF_FILE" ]; then
        cp -f "$SHOES_CONF_FILE" "${SHOES_CONF_FILE}.bak.$(date +%Y%m%d%H%M%S)"
    fi
    mv -f "$_cand" "$SHOES_CONF_FILE"
    chmod 600 "$SHOES_CONF_FILE"
}

# ---- 6. 内核调优、防火墙与服务托管 ----
apply_sysctl_tuning() {
    if [ "$ENABLE_HY2" -eq 0 ]; then
        if ! ask_yn "是否顺带尝试开启 TCP BBR 拥塞控制以优化代理速度？" "Y"; then
            return 0
        fi
    else
        info "已启用 Hysteria2 (QUIC)，shoes 默认请求 8 MiB UDP 缓冲区 (net.core.rmem_max / wmem_max)。"
        if ! ask_yn "是否自动写入 /etc/sysctl.d/99-shoes.conf 调大 UDP 缓冲区并尝试开启 BBR？" "Y"; then
            return 0
        fi
    fi

    if [ ! -w /proc/sys/net/core/rmem_max ] 2>/dev/null; then
        warn "当前环境可能为受限容器，无法修改内核 sysctl 参数，已跳过。"
        return 0
    fi

    mkdir -p /etc/sysctl.d
    _sc="/etc/sysctl.d/99-shoes.conf"
    {
        printf '# Generated by shoes setup script\n'
        if [ "$ENABLE_HY2" -eq 1 ]; then
            printf 'net.core.rmem_max = 8388608\n'
            printf 'net.core.wmem_max = 8388608\n'
            printf 'net.core.rmem_default = 262144\n'
            printf 'net.core.wmem_default = 262144\n'
        fi
        if grep -qw bbr /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null \
            || { command -v modprobe >/dev/null 2>&1 && modprobe tcp_bbr >/dev/null 2>&1; }; then
            printf 'net.core.default_qdisc = fq\n'
            printf 'net.ipv4.tcp_congestion_control = bbr\n'
        fi
    } > "$_sc"

    sysctl -p "$_sc" >/dev/null 2>&1 || warn "部分 sysctl 参数在当前内核下未能生效 (不影响 shoes 启动)。"
    ok "内核网络参数配置已应用 (${_sc})。"
}

configure_firewall() {
    _fw_tcp=""
    _fw_udp=""
    if [ "$ENABLE_VLESS_WS" -eq 1 ]; then _fw_tcp="${_fw_tcp} ${VLESS_WS_PORT}"; fi
    if [ "$ENABLE_ANYTLS" -eq 1 ];   then _fw_tcp="${_fw_tcp} ${ANYTLS_PORT}"; fi
    if [ "$ENABLE_REALITY" -eq 1 ];  then _fw_tcp="${_fw_tcp} ${REALITY_PORT}"; fi
    if [ "$CERT_TYPE" = "acme" ] && [ "$ACME_CHALLENGE" = "http01" ]; then _fw_tcp="${_fw_tcp} ${ACME_HTTP_PORT}"; fi
    if [ "$ENABLE_HY2" -eq 1 ];      then _fw_udp="${_fw_udp} ${HY2_PORT}"; fi

    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qi "Status: active"; then
        if ask_yn "检测到 UFW 防火墙已启用，是否自动放行上述 TCP/UDP 端口？" "Y"; then
            for _p in $_fw_tcp; do ufw allow "${_p}/tcp" >/dev/null 2>&1 || true; done
            for _p in $_fw_udp; do ufw allow "${_p}/udp" >/dev/null 2>&1 || true; done
            ok "已在 UFW 中放行所需端口。"
        fi
    elif command -v iptables >/dev/null 2>&1; then
        _in_policy=$(iptables -S INPUT 2>/dev/null | awk '$1 == "-P" && $2 == "INPUT" {print $3; exit}' || true)
        if [ "$_in_policy" = "DROP" ] || [ "$_in_policy" = "REJECT" ]; then
            if ask_yn "检测到 iptables INPUT 默认策略为 ${_in_policy}，是否自动添加放行规则？" "Y"; then
                for _p in $_fw_tcp; do
                    iptables -C INPUT -p tcp --dport "$_p" -j ACCEPT 2>/dev/null \
                        || iptables -I INPUT -p tcp --dport "$_p" -j ACCEPT 2>/dev/null || true
                done
                for _p in $_fw_udp; do
                    iptables -C INPUT -p udp --dport "$_p" -j ACCEPT 2>/dev/null \
                        || iptables -I INPUT -p udp --dport "$_p" -j ACCEPT 2>/dev/null || true
                done
                ok "已向 iptables 添加放行规则 (重启后持久化请视发行版保存规则)。"
            fi
        fi
    fi
}

setup_service() {
    mkdir -p "$SHOES_LOG_DIR"
    if [ "$INIT_SYS" = "systemd" ]; then
        cat > /etc/systemd/system/shoes.service <<EOF
[Unit]
Description=shoes multi-protocol proxy server
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
ExecStart=${SHOES_BIN} -l ${SHOES_LOG_DIR}/shoes.log -l - ${SHOES_CONF_FILE}
ExecReload=/bin/kill -HUP \$MAINPID
Restart=on-failure
RestartSec=3
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
EOF
        if [ -d /run/systemd/system ] && command -v systemctl >/dev/null 2>&1; then
            systemctl daemon-reload
            systemctl enable shoes >/dev/null 2>&1 || true
            systemctl restart shoes || true
            sleep 2
            if systemctl is-active --quiet shoes; then
                ok "systemd 服务 shoes 已启动并设为开机自启！"
            else
                err "shoes 服务未能正常保持运行，最近日志如下:"
                journalctl -u shoes -n 30 --no-pager 2>/dev/null || tail -n 30 "${SHOES_LOG_DIR}/shoes.log" 2>/dev/null || true
                exit 1
            fi
        else
            warn "已写入 /etc/systemd/system/shoes.service，但当前未运行 systemd。请手动执行: ${SHOES_BIN} -l ${SHOES_LOG_DIR}/shoes.log ${SHOES_CONF_FILE}"
        fi
    elif [ "$INIT_SYS" = "openrc" ]; then
        cat > /etc/init.d/shoes <<EOF
#!/sbin/openrc-run

name="shoes"
description="shoes multi-protocol proxy server"
command="${SHOES_BIN}"
command_args="-l ${SHOES_LOG_DIR}/shoes.log ${SHOES_CONF_FILE}"
command_background="yes"
pidfile="/run/shoes.pid"
rc_ulimit="-n 1048576"
extra_started_commands="reload"

depend() {
    need net
    after firewall
}

start_pre() {
    checkpath --directory --mode 0755 "${SHOES_LOG_DIR}"
    "${SHOES_BIN}" check "${SHOES_CONF_FILE}"
}

reload() {
    ebegin "Reloading shoes configuration"
    start-stop-daemon --signal HUP --pidfile "\${pidfile}"
    eend \$?
}
EOF
        chmod 755 /etc/init.d/shoes
        if command -v rc-update >/dev/null 2>&1 && command -v rc-service >/dev/null 2>&1; then
            rc-update add shoes default >/dev/null 2>&1 || true
            rc-service shoes restart || rc-service shoes start || true
            sleep 2
            if rc-service shoes status >/dev/null 2>&1; then
                ok "OpenRC 服务 shoes 已启动并设为开机自启！"
            else
                err "shoes 服务未能正常保持运行，最近日志如下:"
                tail -n 30 "${SHOES_LOG_DIR}/shoes.log" 2>/dev/null || true
                exit 1
            fi
        else
            warn "已写入 /etc/init.d/shoes，但未检测到 OpenRC 工具。请手动运行: ${SHOES_BIN} -l ${SHOES_LOG_DIR}/shoes.log ${SHOES_CONF_FILE}"
        fi
    fi
}

install_self_ctl() {
    # 将脚本复制到 /etc/shoes/install.sh 并创建 shoes-ctl 快捷管理命令
    # 若通过 `curl ... | sh` 管道运行 ($0 非真实文件)，自动拉取脚本落地
    mkdir -p "$SHOES_CONF_DIR" "$(dirname "$SHOES_CTL")"
    _self_path="$0"
    _dest_script="${SHOES_CONF_DIR}/install.sh"
    if [ -f "$_self_path" ]; then
        cp -f "$_self_path" "${_dest_script}.tmp"
        chmod 700 "${_dest_script}.tmp"
        mv -f "${_dest_script}.tmp" "$_dest_script"
        ln -sf "$_dest_script" "$SHOES_CTL"
        ok "已安装管理指令: shoes-ctl (随时输入 shoes-ctl 打开管理菜单)"
    elif command -v curl >/dev/null 2>&1; then
        if curl -fsSL --max-time 20 "$SHOES_SCRIPT_URL" -o "${_dest_script}.tmp" 2>/dev/null \
            && sh -n "${_dest_script}.tmp" 2>/dev/null; then
            chmod 700 "${_dest_script}.tmp"
            mv -f "${_dest_script}.tmp" "$_dest_script"
            ln -sf "$_dest_script" "$SHOES_CTL"
            ok "已自动拉取并安装管理指令: shoes-ctl (随时输入 shoes-ctl 打开管理菜单)"
        else
            rm -f "${_dest_script}.tmp"
            warn "无法自动保存管理脚本，请手动下载 install.sh 后运行以启用 shoes-ctl。"
        fi
    fi
    return 0
}

# ---- 7. 生成 v2rayN 节点链接与 Base64 订阅 ----
generate_subscriptions() {
    _nodes_out="${1:-$SHOES_NODES_FILE}"
    _sub_out="${2:-$SHOES_SUB_FILE}"
    _sum_out="${3:-$SHOES_SUMMARY_FILE}"

    _direct_insecure=0
    if [ "$CERT_TRUST_DIRECT" -eq 0 ]; then
        _direct_insecure=1
    fi

    : > "$_nodes_out"

    _link_ws=""
    _link_anytls=""
    _link_hy2=""
    _link_reality=""

    # 1) VLESS + WS (CF)
    if [ "$ENABLE_VLESS_WS" -eq 1 ]; then
        _host_fmt=$(format_uri_host "$VLESS_WS_CONNECT_HOST")
        _path_enc=$(urlencode "$VLESS_WS_PATH")
        _dom_enc=$(urlencode "$VLESS_WS_DOMAIN")
        _rem_enc=$(urlencode "${NODE_PREFIX}-VLESS-WS-CF")
        if [ "$VLESS_WS_EDGE_TLS" -eq 1 ]; then
            _link_ws="vless://${VLESS_WS_UUID}@${_host_fmt}:${VLESS_WS_EDGE_PORT}?encryption=none&security=tls&sni=${_dom_enc}&fp=chrome&type=ws&host=${_dom_enc}&path=${_path_enc}&alpn=http%2F1.1#${_rem_enc}"
        else
            _link_ws="vless://${VLESS_WS_UUID}@${_host_fmt}:${VLESS_WS_EDGE_PORT}?encryption=none&security=none&type=ws&host=${_dom_enc}&path=${_path_enc}#${_rem_enc}"
        fi
        printf '%s\n' "$_link_ws" >> "$_nodes_out"
    fi

    # 2) AnyTLS
    if [ "$ENABLE_ANYTLS" -eq 1 ]; then
        _host_fmt=$(format_uri_host "$ANYTLS_CONNECT_HOST")
        _pw_enc=$(urlencode "$ANYTLS_PASSWORD")
        _sni_enc=$(urlencode "$CERT_DOMAIN")
        _rem_enc=$(urlencode "${NODE_PREFIX}-AnyTLS")
        _link_anytls="anytls://${_pw_enc}@${_host_fmt}:${ANYTLS_PORT}?sni=${_sni_enc}&fp=chrome&insecure=${_direct_insecure}#${_rem_enc}"
        printf '%s\n' "$_link_anytls" >> "$_nodes_out"
    fi

    # 3) Hysteria2
    if [ "$ENABLE_HY2" -eq 1 ]; then
        _host_fmt=$(format_uri_host "$HY2_CONNECT_HOST")
        _pw_enc=$(urlencode "$HY2_PASSWORD")
        _sni_enc=$(urlencode "$CERT_DOMAIN")
        _rem_enc=$(urlencode "${NODE_PREFIX}-Hysteria2")
        _link_hy2="hysteria2://${_pw_enc}@${_host_fmt}:${HY2_PORT}/?sni=${_sni_enc}&alpn=h3&insecure=${_direct_insecure}#${_rem_enc}"
        printf '%s\n' "$_link_hy2" >> "$_nodes_out"
    fi

    # 4) VLESS + Reality (+ Vision)
    if [ "$ENABLE_REALITY" -eq 1 ]; then
        _host_fmt=$(format_uri_host "$REALITY_CONNECT_HOST")
        _sni_enc=$(urlencode "$REALITY_SNI")
        _pbk_enc=$(urlencode "$REALITY_PUB_KEY")
        _rem_enc=$(urlencode "${NODE_PREFIX}-Reality")
        if [ "$REALITY_VISION" -eq 1 ]; then
            _link_reality="vless://${REALITY_UUID}@${_host_fmt}:${REALITY_PORT}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${_sni_enc}&fp=chrome&pbk=${_pbk_enc}&sid=${REALITY_SHORT_ID}&type=tcp&headerType=none#${_rem_enc}"
        else
            _link_reality="vless://${REALITY_UUID}@${_host_fmt}:${REALITY_PORT}?encryption=none&security=reality&sni=${_sni_enc}&fp=chrome&pbk=${_pbk_enc}&sid=${REALITY_SHORT_ID}&type=tcp&headerType=none#${_rem_enc}"
        fi
        printf '%s\n' "$_link_reality" >> "$_nodes_out"
    fi

    _sub_b64=$(b64_encode < "$_nodes_out")
    printf '%s\n' "$_sub_b64" > "$_sub_out"

    # 生成人类可读摘要文件
    {
        printf '========================================================================\n'
        printf 'shoes 部署摘要与 v2rayN 订阅信息\n'
        printf '========================================================================\n'
        printf '配置文件: %s\n' "$SHOES_CONF_FILE"
        printf '日志文件: %s/shoes.log\n' "$SHOES_LOG_DIR"
        printf '证书类型: %s' "$CERT_TYPE"
        if [ -n "$CERT_DOMAIN" ]; then printf ' (SNI/域名: %s)' "$CERT_DOMAIN"; fi
        printf '\n\n'

        printf '%s\n' '--- 需放行端口清单 (本地防火墙 + 云厂商安全组) ---'
        if [ "$ENABLE_VLESS_WS" -eq 1 ]; then printf '  - TCP %-5s : VLESS + WS (CF)\n' "$VLESS_WS_PORT"; fi
        if [ "$ENABLE_ANYTLS" -eq 1 ];   then printf '  - TCP %-5s : AnyTLS\n' "$ANYTLS_PORT"; fi
        if [ "$ENABLE_HY2" -eq 1 ];      then printf '  - UDP %-5s : Hysteria2 (QUIC)\n' "$HY2_PORT"; fi
        if [ "$ENABLE_REALITY" -eq 1 ];  then printf '  - TCP %-5s : VLESS + Reality\n' "$REALITY_PORT"; fi
        if [ "$CERT_TYPE" = "acme" ] && [ "$ACME_CHALLENGE" = "http01" ]; then
            printf '  - TCP %-5s : ACME HTTP-01 证书签发/续期\n' "$ACME_HTTP_PORT"
        fi
        printf '\n'

        printf '%s\n' '--- v2rayN 单个节点分享链接 (可直接全选复制，在 v2rayN 按 Ctrl+V 导入) ---'
        if [ -n "$_link_ws" ];      then printf '[VLESS+WS+CF]\n%s\n\n' "$_link_ws"; fi
        if [ -n "$_link_anytls" ];  then printf '[AnyTLS]\n%s\n\n' "$_link_anytls"; fi
        if [ -n "$_link_hy2" ];     then printf '[Hysteria2]\n%s\n\n' "$_link_hy2"; fi
        if [ -n "$_link_reality" ]; then printf '[VLESS+Reality]\n%s\n\n' "$_link_reality"; fi

        printf '%s\n' '--- v2rayN Base64 合并订阅内容 (也可直接复制导入或托管为订阅文件) ---'
        printf '%s\n\n' "$_sub_b64"

        printf '%s\n' '--- 使用注意事项 ---'
        if [ "$ENABLE_VLESS_WS" -eq 1 ]; then
            if [ "$VLESS_WS_ORIGIN_TLS" -eq 1 ]; then
                if [ "$CERT_TYPE" = "selfsigned" ]; then
                    printf '* [Cloudflare] 自签证书请将 CF SSL/TLS 模式设为: Full (完全)，勿选 Full (Strict)。\n'
                else
                    printf '* [Cloudflare] 有效域名证书 / CF Origin CA 可将 CF SSL/TLS 模式设为: Full (Strict)。\n'
                fi
            else
                printf '* [Cloudflare] 明文 WS 回源请将 CF SSL/TLS 模式设为: Flexible (灵活)。\n'
            fi
            printf '* [Cloudflare] 请在 CF 后台 -> Network 中确认 WebSockets 处于开启状态。\n'
        fi
        if [ "$ENABLE_ANYTLS" -eq 1 ]; then
            printf '* [v2rayN - AnyTLS] AnyTLS 节点需在 v2rayN 中使用 sing-box 核心 (如 v2rayN 7.x + sing-box >= 1.12)。\n'
        fi
        if [ "$ENABLE_HY2" -eq 1 ]; then
            printf '* [v2rayN - Hysteria2] 需使用支持 Hysteria2 的核心 (sing-box 或 hysteria2)，且务必放行云安全组 UDP %s 端口。\n' "$HY2_PORT"
        fi
        if [ "$CERT_TYPE" = "acme" ]; then
            printf '* [ACME 证书] shoes 启动后会后台自动向 Let'\''s Encrypt 申请证书，首次签发通常需 10-60 秒；签发完成前 TLS 握手会暂时失败，可查看日志: tail -f %s/shoes.log\n' "$SHOES_LOG_DIR"
        fi
    } > "$_sum_out"

    chmod 600 "$_nodes_out" "$_sub_out" "$_sum_out" 2>/dev/null || true
}

show_summary() {
    if [ -f "$SHOES_SUMMARY_FILE" ]; then
        cat "$SHOES_SUMMARY_FILE"
    else
        warn "尚未找到订阅摘要文件 (${SHOES_SUMMARY_FILE})。"
    fi
}

# ---- 8. 管理菜单与配置修改 (shoes-ctl) ----
ensure_state_loaded() {
    if load_state "$SHOES_STATE_FILE"; then
        if [ -z "$DEFAULT_PUBLIC_IP" ]; then
            detect_public_ips
        fi
        detect_bind_mode
        return 0
    fi
    warn "未找到参数状态文件 (${SHOES_STATE_FILE}，可能是旧版本脚本部署)。"
    if ask_yn "是否立即运行完整配置向导以生成并保存状态文件？" "Y"; then
        USED_TCP_PORTS=""
        USED_UDP_PORTS=""
        run_full_config_wizard
    fi
    return 1
}

apply_and_refresh_config() {
    _arc_sysctl="${1:-0}"
    recompute_needs_cert
    write_and_validate_config
    if [ "$_arc_sysctl" -eq 1 ]; then
        apply_sysctl_tuning
    fi
    configure_firewall
    setup_service
    save_state "$SHOES_STATE_FILE"
    generate_subscriptions "$SHOES_NODES_FILE" "$SHOES_SUB_FILE" "$SHOES_SUMMARY_FILE"
    printf '\n'
    show_summary
    return 0
}

menu_configure_other_protocols() {
    if ! ensure_state_loaded; then
        return 0
    fi
    while :; do
        section "配置其他协议 (新增 / 停用协议，保留现有协议参数)"
        _st_ws="未启用"
        if [ "$ENABLE_VLESS_WS" -eq 1 ]; then _st_ws="已启用 (TCP ${VLESS_WS_PORT}, CF: ${VLESS_WS_DOMAIN})"; fi
        _st_any="未启用"
        if [ "$ENABLE_ANYTLS" -eq 1 ]; then _st_any="已启用 (TCP ${ANYTLS_PORT})"; fi
        _st_hy2="未启用"
        if [ "$ENABLE_HY2" -eq 1 ]; then _st_hy2="已启用 (UDP ${HY2_PORT})"; fi
        _st_real="未启用"
        if [ "$ENABLE_REALITY" -eq 1 ]; then _st_real="已启用 (TCP ${REALITY_PORT}, SNI: ${REALITY_SNI})"; fi

        printf '  1) VLESS + WebSocket (CF) : %s\n' "$_st_ws"
        printf '  2) AnyTLS                 : %s\n' "$_st_any"
        printf '  3) Hysteria2 (Hy2)        : %s\n' "$_st_hy2"
        printf '  4) VLESS + Reality        : %s\n' "$_st_real"
        printf '  0) 返回主菜单\n'
        printf '\n'
        info "选择「未启用」的协议将新增配置并保留已有节点；选择「已启用」的协议可将其停用。"

        ask "请选择协议编号 (0-4)" "0" _mp_act
        case "$_mp_act" in
            0) return 0 ;;
            1)
                if [ "$ENABLE_VLESS_WS" -eq 1 ]; then
                    if [ $(( ENABLE_ANYTLS + ENABLE_HY2 + ENABLE_REALITY )) -eq 0 ]; then
                        warn "至少需要保留一个已启用的协议。"
                        continue
                    fi
                    if ask_yn "确定要停用 VLESS + WS (CF) 吗？" "N"; then
                        ENABLE_VLESS_WS=0
                        apply_and_refresh_config 0
                    fi
                else
                    rebuild_reserved_ports "vless_ws"
                    configure_vless_ws_mode
                    ENABLE_VLESS_WS=1
                    recompute_needs_cert
                    if [ "$NEEDS_CERT" -eq 1 ] && [ "$CERT_TYPE" = "none" ]; then
                        configure_certificates
                    fi
                    configure_single_vless_ws 0
                    apply_and_refresh_config 0
                fi
                ;;
            2)
                if [ "$ENABLE_ANYTLS" -eq 1 ]; then
                    if [ $(( ENABLE_VLESS_WS + ENABLE_HY2 + ENABLE_REALITY )) -eq 0 ]; then
                        warn "至少需要保留一个已启用的协议。"
                        continue
                    fi
                    if ask_yn "确定要停用 AnyTLS 吗？" "N"; then
                        ENABLE_ANYTLS=0
                        apply_and_refresh_config 0
                    fi
                else
                    rebuild_reserved_ports "anytls"
                    ENABLE_ANYTLS=1
                    recompute_needs_cert
                    if [ "$NEEDS_CERT" -eq 1 ] && [ "$CERT_TYPE" = "none" ]; then
                        configure_certificates
                    fi
                    configure_single_anytls 0
                    apply_and_refresh_config 0
                fi
                ;;
            3)
                if [ "$ENABLE_HY2" -eq 1 ]; then
                    if [ $(( ENABLE_VLESS_WS + ENABLE_ANYTLS + ENABLE_REALITY )) -eq 0 ]; then
                        warn "至少需要保留一个已启用的协议。"
                        continue
                    fi
                    if ask_yn "确定要停用 Hysteria2 吗？" "N"; then
                        ENABLE_HY2=0
                        apply_and_refresh_config 0
                    fi
                else
                    rebuild_reserved_ports "hy2"
                    ENABLE_HY2=1
                    recompute_needs_cert
                    if [ "$NEEDS_CERT" -eq 1 ] && [ "$CERT_TYPE" = "none" ]; then
                        configure_certificates
                    fi
                    configure_single_hysteria2 0
                    apply_and_refresh_config 1
                fi
                ;;
            4)
                if [ "$ENABLE_REALITY" -eq 1 ]; then
                    if [ $(( ENABLE_VLESS_WS + ENABLE_ANYTLS + ENABLE_HY2 )) -eq 0 ]; then
                        warn "至少需要保留一个已启用的协议。"
                        continue
                    fi
                    if ask_yn "确定要停用 VLESS + Reality 吗？" "N"; then
                        ENABLE_REALITY=0
                        apply_and_refresh_config 0
                    fi
                else
                    rebuild_reserved_ports "reality"
                    ENABLE_REALITY=1
                    configure_single_reality 0
                    apply_and_refresh_config 0
                fi
                ;;
            *) warn "无效选项。" ;;
        esac
    done
}

menu_modify_ports() {
    while :; do
        section "修改端口配置 (随机或手动指定)"
        if [ "$ENABLE_VLESS_WS" -eq 1 ]; then
            printf '  1) VLESS + WS (CF)   当前 TCP 端口: %s (边缘端口: %s)\n' "$VLESS_WS_PORT" "$VLESS_WS_EDGE_PORT"
        fi
        if [ "$ENABLE_ANYTLS" -eq 1 ]; then
            printf '  2) AnyTLS            当前 TCP 端口: %s\n' "$ANYTLS_PORT"
        fi
        if [ "$ENABLE_HY2" -eq 1 ]; then
            printf '  3) Hysteria2 (Hy2)   当前 UDP 端口: %s\n' "$HY2_PORT"
        fi
        if [ "$ENABLE_REALITY" -eq 1 ]; then
            printf '  4) VLESS + Reality   当前 TCP 端口: %s\n' "$REALITY_PORT"
        fi
        if [ "$CERT_TYPE" = "acme" ] && [ "$ACME_CHALLENGE" = "http01" ]; then
            printf '  5) ACME HTTP-01      当前 TCP 端口: %s\n' "$ACME_HTTP_PORT"
        fi
        printf '  0) 返回上级菜单\n'

        ask "请选择要修改端口的项目" "0" _mpt_act
        case "$_mpt_act" in
            0) return 0 ;;
            1)
                if [ "$ENABLE_VLESS_WS" -ne 1 ]; then warn "该协议未启用。"; continue; fi
                rebuild_reserved_ports "vless_ws"
                configure_vless_ws_port_only
                apply_and_refresh_config 0
                ;;
            2)
                if [ "$ENABLE_ANYTLS" -ne 1 ]; then warn "该协议未启用。"; continue; fi
                rebuild_reserved_ports "anytls"
                prompt_port "AnyTLS" "tcp" ANYTLS_PORT "" "$ANYTLS_PORT"
                apply_and_refresh_config 0
                ;;
            3)
                if [ "$ENABLE_HY2" -ne 1 ]; then warn "该协议未启用。"; continue; fi
                rebuild_reserved_ports "hy2"
                prompt_port "Hysteria2" "udp" HY2_PORT "" "$HY2_PORT"
                apply_and_refresh_config 0
                ;;
            4)
                if [ "$ENABLE_REALITY" -ne 1 ]; then warn "该协议未启用。"; continue; fi
                rebuild_reserved_ports "reality"
                prompt_port "VLESS+Reality" "tcp" REALITY_PORT "" "$REALITY_PORT"
                apply_and_refresh_config 0
                ;;
            5)
                if [ "$CERT_TYPE" != "acme" ] || [ "$ACME_CHALLENGE" != "http01" ]; then warn "当前未使用 ACME HTTP-01。"; continue; fi
                rebuild_reserved_ports "acme_http"
                prompt_port "ACME HTTP-01" "tcp" ACME_HTTP_PORT "" "$ACME_HTTP_PORT"
                apply_and_refresh_config 0
                ;;
            *) warn "无效选项。" ;;
        esac
    done
}

menu_modify_protocol_params() {
    while :; do
        section "修改已启用协议的详细参数"
        if [ "$ENABLE_VLESS_WS" -eq 1 ]; then
            printf '  1) VLESS + WS (CF)   (域名: %s, 路径: %s, 优选: %s)\n' "$VLESS_WS_DOMAIN" "$VLESS_WS_PATH" "$VLESS_WS_CONNECT_HOST"
        fi
        if [ "$ENABLE_ANYTLS" -eq 1 ]; then
            printf '  2) AnyTLS            (直连地址: %s)\n' "$ANYTLS_CONNECT_HOST"
        fi
        if [ "$ENABLE_HY2" -eq 1 ]; then
            printf '  3) Hysteria2 (Hy2)   (直连地址: %s)\n' "$HY2_CONNECT_HOST"
        fi
        if [ "$ENABLE_REALITY" -eq 1 ]; then
            printf '  4) VLESS + Reality   (SNI: %s, Vision: %s, 直连地址: %s)\n' "$REALITY_SNI" "$REALITY_VISION" "$REALITY_CONNECT_HOST"
        fi
        printf '  0) 返回上级菜单\n'

        ask "请选择要修改参数的协议" "0" _mpp_act
        case "$_mpp_act" in
            0) return 0 ;;
            1)
                if [ "$ENABLE_VLESS_WS" -ne 1 ]; then warn "该协议未启用。"; continue; fi
                if ask_yn "是否更改 WSS/WS 回源模式 (当前 ORIGIN_TLS=${VLESS_WS_ORIGIN_TLS})？" "N"; then
                    configure_vless_ws_mode
                    recompute_needs_cert
                    if [ "$NEEDS_CERT" -eq 1 ] && [ "$CERT_TYPE" = "none" ]; then
                        rebuild_reserved_ports ""
                        configure_certificates
                    fi
                fi
                configure_single_vless_ws 1
                apply_and_refresh_config 0
                ;;
            2)
                if [ "$ENABLE_ANYTLS" -ne 1 ]; then warn "该协议未启用。"; continue; fi
                configure_single_anytls 1
                apply_and_refresh_config 0
                ;;
            3)
                if [ "$ENABLE_HY2" -ne 1 ]; then warn "该协议未启用。"; continue; fi
                configure_single_hysteria2 1
                apply_and_refresh_config 0
                ;;
            4)
                if [ "$ENABLE_REALITY" -ne 1 ]; then warn "该协议未启用。"; continue; fi
                configure_single_reality 1
                apply_and_refresh_config 0
                ;;
            *) warn "无效选项。" ;;
        esac
    done
}

menu_modify_existing_params() {
    if ! ensure_state_loaded; then
        return 0
    fi
    while :; do
        section "修改端口、证书等已配置参数"
        printf '  1) 修改证书配置       (当前: %s%s)\n' "$CERT_TYPE" "$(if [ -n "$CERT_DOMAIN" ]; then printf ', %s' "$CERT_DOMAIN"; fi)"
        printf '  2) 修改协议监听端口   (随机或手动指定)\n'
        printf '  3) 修改协议详细参数   (域名 / 优选IP / 路径 / 密码 / UUID / Reality 伪装等)\n'
        printf '  4) 修改节点名称前缀   (当前: %s)\n' "$NODE_PREFIX"
        printf '  5) 完整重新配置所有协议与证书\n'
        printf '  0) 返回主菜单\n'

        ask "请选择操作 (0-5)" "0" _me_act
        case "$_me_act" in
            0) return 0 ;;
            1)
                recompute_needs_cert
                if [ "$NEEDS_CERT" -eq 0 ]; then
                    warn "当前已启用的协议均不需要 TLS 证书 (例如仅启用了 Reality)。"
                    continue
                fi
                rebuild_reserved_ports "acme_http"
                configure_certificates
                apply_and_refresh_config 0
                ;;
            2) menu_modify_ports ;;
            3) menu_modify_protocol_params ;;
            4)
                ask "请输入新的 v2rayN 节点名称前缀" "$NODE_PREFIX" _new_prefix
                _new_prefix=$(trim_ws "$_new_prefix")
                if [ -n "$_new_prefix" ]; then
                    NODE_PREFIX="$_new_prefix"
                    save_state "$SHOES_STATE_FILE"
                    generate_subscriptions "$SHOES_NODES_FILE" "$SHOES_SUB_FILE" "$SHOES_SUMMARY_FILE"
                    ok "节点名称前缀已更新为: ${NODE_PREFIX}"
                    show_summary
                fi
                ;;
            5)
                USED_TCP_PORTS=""
                USED_UDP_PORTS=""
                run_full_config_wizard
                return 0
                ;;
            *) warn "无效选项。" ;;
        esac
    done
}

check_script_update() {
    section "检查脚本与 shoes 版本更新"
    info "当前脚本版本: v${SCRIPT_VERSION}"
    info "脚本更新地址: ${SHOES_SCRIPT_URL}"

    _upd_tmp=$(mktemp)
    if ! curl -fsSL --max-time 20 "$SHOES_SCRIPT_URL" -o "$_upd_tmp"; then
        rm -f "$_upd_tmp"
        err "无法连接脚本更新源，请检查 VPS 网络或通过 SHOES_SCRIPT_URL 指定镜像地址。"
        return 1
    fi

    if ! sh -n "$_upd_tmp" 2>/dev/null; then
        rm -f "$_upd_tmp"
        err "下载的远端脚本语法校验失败，已放弃更新以保护本地环境。"
        return 1
    fi

    _remote_ver=$(sed -n 's/^SCRIPT_VERSION="\([^"]*\)".*/\1/p' "$_upd_tmp" | head -n 1 || true)
    if [ -z "$_remote_ver" ]; then
        _remote_ver="unknown"
    fi

    _local_script="${SHOES_CONF_DIR}/install.sh"
    if [ ! -f "$_local_script" ] && [ -f "$0" ]; then
        _local_script="$0"
    fi

    _local_sha=""
    if [ -f "$_local_script" ] && command -v sha256sum >/dev/null 2>&1; then
        _local_sha=$(sha256sum "$_local_script" | awk '{print $1}')
    fi
    _remote_sha=""
    if command -v sha256sum >/dev/null 2>&1; then
        _remote_sha=$(sha256sum "$_upd_tmp" | awk '{print $1}')
    fi

    info "远端脚本版本: v${_remote_ver}"
    if [ -n "$_local_sha" ] && [ -n "$_remote_sha" ] && [ "$_local_sha" = "$_remote_sha" ]; then
        ok "当前脚本已是最新版本 (v${SCRIPT_VERSION})。"
        rm -f "$_upd_tmp"
    else
        warn "检测到脚本有新版本或新提交 (本地 v${SCRIPT_VERSION} -> 远端 v${_remote_ver})！"
        if ask_yn "是否立即更新本地脚本 (shoes-ctl)？" "Y"; then
            mkdir -p "$SHOES_CONF_DIR" "$(dirname "$SHOES_CTL")"
            chmod 700 "$_upd_tmp"
            mv -f "$_upd_tmp" "${SHOES_CONF_DIR}/install.sh"
            ln -sf "${SHOES_CONF_DIR}/install.sh" "$SHOES_CTL"
            ok "脚本已更新至 v${_remote_ver}！"
            if [ "${SHOES_NO_EXEC_ON_UPDATE:-0}" != "1" ]; then
                info "正在重新加载新版管理脚本..."
                exec "$SHOES_CTL"
            fi
        else
            rm -f "$_upd_tmp"
            info "已取消脚本更新。"
        fi
    fi

    # 顺带检查 shoes 核心二进制版本
    if [ -x "$SHOES_BIN" ]; then
        _cur_bin_ver=$("$SHOES_BIN" -V 2>/dev/null | awk '{print $2}' || true)
        _lat_bin_tag=$(resolve_release_tag 2>/dev/null || true)
        if [ -n "$_cur_bin_ver" ] && [ -n "$_lat_bin_tag" ]; then
            _lat_clean=$(printf '%s' "$_lat_bin_tag" | sed 's/^v//')
            if [ "$_cur_bin_ver" = "$_lat_clean" ]; then
                ok "shoes 核心二进制已是最新版本 (${_lat_bin_tag})。"
            else
                warn "检测到 shoes 核心有新版本: 本地 ${_cur_bin_ver} -> 最新 ${_lat_bin_tag}"
                if ask_yn "是否顺带更新 shoes 核心二进制？" "N"; then
                    install_shoes_binary
                    service_restart
                fi
            fi
        fi
    fi
    return 0
}

service_status() {
    if [ "$INIT_SYS" = "systemd" ] && [ -d /run/systemd/system ]; then
        systemctl status shoes --no-pager -l || true
    elif [ "$INIT_SYS" = "openrc" ] && command -v rc-service >/dev/null 2>&1; then
        rc-service shoes status || true
    else
        pgrep -a shoes || warn "shoes 进程未运行。"
    fi
    printf '\n--- 最近 20 行日志 (%s/shoes.log) ---\n' "$SHOES_LOG_DIR"
    tail -n 20 "${SHOES_LOG_DIR}/shoes.log" 2>/dev/null || warn "暂无日志文件。"
}

service_restart() {
    if [ -f "$SHOES_CONF_FILE" ]; then
        "$SHOES_BIN" check "$SHOES_CONF_FILE" || die "配置文件校验未通过，取消重启。"
    fi
    if [ "$INIT_SYS" = "systemd" ] && [ -d /run/systemd/system ]; then
        if systemctl restart shoes; then ok "shoes 已重启。"; else err "shoes 重启失败。"; fi
    elif [ "$INIT_SYS" = "openrc" ] && command -v rc-service >/dev/null 2>&1; then
        if rc-service shoes restart; then ok "shoes 已重启。"; else err "shoes 重启失败。"; fi
    else
        warn "未检测到 systemd/OpenRC，请手动重启进程。"
    fi
}

uninstall_shoes() {
    warn "即将卸载 shoes，移除二进制、服务文件及 ${SHOES_CONF_DIR}。"
    if ! ask_yn "确认彻底卸载吗？" "N"; then
        return 0
    fi
    if [ "$INIT_SYS" = "systemd" ] && [ -d /run/systemd/system ]; then
        systemctl disable --now shoes >/dev/null 2>&1 || true
        rm -f /etc/systemd/system/shoes.service
        systemctl daemon-reload >/dev/null 2>&1 || true
    elif [ "$INIT_SYS" = "openrc" ]; then
        rc-service shoes stop >/dev/null 2>&1 || true
        rc-update del shoes default >/dev/null 2>&1 || true
        rm -f /etc/init.d/shoes
    fi
    rm -f "$SHOES_BIN" "$SHOES_CTL" /etc/sysctl.d/99-shoes.conf
    rm -rf "$SHOES_CONF_DIR" "$SHOES_STATE_DIR" "$SHOES_LOG_DIR" "$SHOES_DOC_DIR"
    ok "shoes 已完全卸载。"
    exit 0
}

run_full_config_wizard() {
    detect_bind_mode
    detect_public_ips
    check_clock_hint
    select_protocols
    configure_certificates
    configure_protocols
    write_and_validate_config
    apply_sysctl_tuning
    configure_firewall
    setup_service
    save_state "$SHOES_STATE_FILE"
    generate_subscriptions "$SHOES_NODES_FILE" "$SHOES_SUB_FILE" "$SHOES_SUMMARY_FILE"
    install_self_ctl
    printf '\n'
    show_summary
}

management_menu() {
    while :; do
        section "shoes-ctl 管理面板 v${SCRIPT_VERSION} (${OS_PRETTY} / ${ARCH_NORM})"
        printf '  1) 配置其他协议       (新增或停用 VLESS+WS / AnyTLS / Hy2 / Reality)\n'
        printf '  2) 修改已配置参数     (端口 / 证书 / 域名 / 密码 / 节点前缀等)\n'
        printf '  3) 查看订阅链接       (v2rayN 节点分享链接与 Base64 合并订阅)\n'
        printf '  4) 检查脚本的更新     (检查并一键更新 shoes-ctl 脚本与核心版本)\n'
        printf '  ------------------------------------------------------------------\n'
        printf '  5) 查看服务状态与日志\n'
        printf '  6) 重启 shoes 服务\n'
        printf '  7) 更新 shoes 核心至最新版本\n'
        printf '  8) 卸载 shoes\n'
        printf '  0) 退出\n'
        ask "请选择操作 (0-8)" "3" _mm_act
        case "$_mm_act" in
            1) menu_configure_other_protocols ;;
            2) menu_modify_existing_params ;;
            3) show_summary ;;
            4) check_script_update ;;
            5) service_status ;;
            6) service_restart ;;
            7)
                install_shoes_binary
                service_restart
                ;;
            8) uninstall_shoes ;;
            0) exit 0 ;;
            *) warn "无效选项。" ;;
        esac
    done
}

# ---- 主入口 ----
main() {
    require_root
    detect_os
    detect_arch

    case "${1-}" in
        sub|links|show)
            show_summary
            return 0
            ;;
        status|log|logs)
            service_status
            return 0
            ;;
        restart)
            service_restart
            return 0
            ;;
        update|upgrade)
            check_script_update
            return 0
            ;;
        --reinstall)
            section "shoes VPS 重新安装 (v${SCRIPT_VERSION})"
            ok "操作系统 : ${OS_PRETTY} (${OS_FAMILY}, 包管理: ${PKG_MGR}, 服务: ${INIT_SYS})"
            ok "系统架构 : ${ARCH_RAW} -> ${TARGET_TRIPLE}"
            install_dependencies
            install_shoes_binary
            run_full_config_wizard
            return 0
            ;;
    esac

    section "shoes VPS 自动化部署脚本 v${SCRIPT_VERSION}"
    ok "操作系统 : ${OS_PRETTY} (${OS_FAMILY}, 包管理: ${PKG_MGR}, 服务: ${INIT_SYS})"
    ok "系统架构 : ${ARCH_RAW} -> ${TARGET_TRIPLE}"

    if [ -x "$SHOES_BIN" ] && [ -f "$SHOES_CONF_FILE" ]; then
        management_menu
        return 0
    fi

    install_dependencies
    install_shoes_binary
    run_full_config_wizard
}

if [ "${SHOES_SOURCE_ONLY:-0}" != "1" ]; then
    main "$@"
fi
