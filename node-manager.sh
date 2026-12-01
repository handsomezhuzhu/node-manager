#!/usr/bin/env bash
# ============================================================
#  节点服务器一键管理脚本 (node-manager.sh)
#
#  管理组件:
#    1. komari-agent          —— Komari 监控探针 (官方一键脚本)
#    2. Docker + xboard-node  —— Xboard 节点 (Docker 容器)
#    3. fail2ban              —— 防暴力破解 (标准配置)
#    4. IP-Sentinel           —— 可选组件 (官方交互脚本)
#
#  用法:  sudo bash node-manager.sh
#  系统:  Debian / Ubuntu / CentOS / RHEL / Rocky / AlmaLinux
# ============================================================

# ---------------- 颜色与日志 ----------------
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[0;33m'
BLUE='\033[0;34m'; CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'

info()    { echo -e "${BLUE}[信息]${NC} $1"; }
success() { echo -e "${GREEN}[成功]${NC} $1"; }
warn()    { echo -e "${YELLOW}[警告]${NC} $1"; }
error()   { echo -e "${RED}[错误]${NC} $1"; }
section() {
    echo ""
    echo -e "${BOLD}${CYAN}──────────────────────────────────────────────${NC}"
    echo -e "${BOLD}${CYAN}  $1${NC}"
    echo -e "${BOLD}${CYAN}──────────────────────────────────────────────${NC}"
}

# ---------------- 全局常量 ----------------
KOMARI_UNIT="komari-agent"
KOMARI_BIN="/opt/komari/agent"
KOMARI_INSTALL_URL="https://raw.githubusercontent.com/komari-monitor/komari-agent/refs/heads/main/install.sh"

XBOARD_IMAGE="ghcr.io/cedar2025/xboard-node:latest"
XBOARD_NAME="xboard-node"

IPS_DIR="/opt/ip_sentinel"
IPS_INSTALL_URL="https://raw.githubusercontent.com/hotyue/IP-Sentinel/main/install.sh"
IPS_VERSION_URL="https://raw.githubusercontent.com/hotyue/IP-Sentinel/main/version.txt"

CONF_DIR="/etc/node-manager"
CONF_FILE="${CONF_DIR}/config.conf"

# 已保存的配置 (随安装写入, 更新时复用)
KOMARI_ENDPOINT=""
KOMARI_TOKEN=""
XBOARD_API_HOST=""
XBOARD_API_KEY=""
XBOARD_NODE_ID=""

# 本次操作记录
ACTIONS=()
add_action() { ACTIONS+=("$1"); }

# ---------------- 交互工具 ----------------
# ask 变量名 提示 [默认值] [hide]
ask() {
    local __var="$1" __prompt="$2" __def="${3-}" __hide="${4-}" __in
    local __full="$__prompt"
    [ -n "$__def" ] && __full="$__prompt [默认: $__def]"
    if [ "$__hide" = "hide" ]; then
        read -rp "$__full: " -s __in; echo ""
    else
        read -rp "$__full: " __in
    fi
    [ -z "$__in" ] && __in="$__def"
    printf -v "$__var" '%s' "$__in"
}

# confirm 提示 [默认 Y/N]  → 0=确认 1=取消
confirm() {
    local __def="${2:-Y}" __in __hint
    case "$__def" in Y|y) __hint="Y/n";; *) __hint="y/N";; esac
    read -rp "$1 [${__hint}]: " __in
    [ -z "$__in" ] && __in="$__def"
    case "$__in" in Y|y|yes|YES) return 0;; *) return 1;; esac
}

# version_newer 远端版本 本地版本 → 0 表示远端更新
version_newer() {
    [ "$1" = "$2" ] && return 1
    [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n1)" = "$1" ]
}

# 带 GitHub 镜像加速兜底的下载
gh_get() {
    local url="$1"
    curl -fsSL --connect-timeout 10 --max-time 30 "$url" 2>/dev/null \
        || curl -fsSL --connect-timeout 10 --max-time 30 "https://gh-proxy.com/${url}" 2>/dev/null \
        || curl -fsSL --connect-timeout 10 --max-time 30 "https://ghfast.top/${url}" 2>/dev/null
}

mask_key() {
    local k="$1"
    [ -z "$k" ] && { echo "-"; return; }
    echo "${k:0:4}****${k: -2}"
}

# ---------------- 配置持久化 ----------------
load_config() {
    [ -f "$CONF_FILE" ] && . "$CONF_FILE"
}

save_config() {
    mkdir -p "$CONF_DIR"
    cat > "$CONF_FILE" <<EOF
KOMARI_ENDPOINT="${KOMARI_ENDPOINT}"
KOMARI_TOKEN="${KOMARI_TOKEN}"
XBOARD_API_HOST="${XBOARD_API_HOST}"
XBOARD_API_KEY="${XBOARD_API_KEY}"
XBOARD_NODE_ID="${XBOARD_NODE_ID}"
EOF
    chmod 600 "$CONF_FILE"
}

# ---------------- 环境检测 ----------------
require_root() {
    if [ "$(id -u)" -ne 0 ]; then
        error "请使用 root 用户运行本脚本:  sudo bash $0"
        exit 1
    fi
}

detect_env() {
    if ! command -v curl >/dev/null 2>&1; then
        warn "缺少 curl，正在安装..."
        if command -v apt-get >/dev/null 2>&1; then
            apt-get update -qq >/dev/null 2>&1 && apt-get install -y curl >/dev/null 2>&1
        else
            yum install -y curl >/dev/null 2>&1
        fi
    fi

    if command -v apt-get >/dev/null 2>&1; then
        PKG="apt"
    elif command -v dnf >/dev/null 2>&1; then
        PKG="dnf"
    elif command -v yum >/dev/null 2>&1; then
        PKG="yum"
    else
        error "不支持的系统: 仅支持 Debian/Ubuntu (apt) 与 CentOS/RHEL 系 (yum/dnf)"
        exit 1
    fi

    if [ ! -d /run/systemd/system ]; then
        error "未检测到 systemd，请在常规 Debian/Ubuntu/CentOS 服务器上运行本脚本"
        exit 1
    fi
}

# 服务状态中文化
svc_state() {
    local s
    s=$(systemctl is-active "$1" 2>/dev/null)
    case "$s" in
        active)   echo "运行中" ;;
        inactive) echo "已停止" ;;
        failed)   echo -e "${RED}失败${NC}" ;;
        *)        echo "${s:-未知}" ;;
    esac
}

# ============================================================
#  组件一: komari-agent
# ============================================================
komari_installed() {
    [ -f "$KOMARI_BIN" ] || systemctl list-unit-files 2>/dev/null | grep -q '^komari-agent\.service'
}

komari_local_ver() {
    local v
    v=$(journalctl -u "$KOMARI_UNIT" --no-pager -n 300 2>/dev/null \
        | grep -oE 'Komari Agent v?[0-9]+\.[0-9]+\.[0-9]+' | tail -1 | awk '{print $3}' | sed 's/^v//')
    echo "${v:-未知}"
}

komari_remote_ver() {
    gh_get "https://api.github.com/repos/komari-monitor/komari-agent/releases/latest" \
        | grep -m1 '"tag_name"' \
        | sed -E 's/.*"tag_name":[[:space:]]*"([^"]+)".*/\1/' | sed 's/^v//'
}

# 执行官方安装脚本 (安装 / 更新 / 修复通用)
komari_run_installer() {
    local ep="$1" tk="$2"
    info "执行 Komari 官方安装脚本 ..."
    if command -v wget >/dev/null 2>&1; then
        wget -qO- "$KOMARI_INSTALL_URL" | bash -s -- -e "$ep" -t "$tk"
    else
        curl -fsSL "$KOMARI_INSTALL_URL" | bash -s -- -e "$ep" -t "$tk"
    fi
}

komari_do_install() {
    local ep tk
    info "请填写 Komari 面板信息 (在 Komari 后台「添加节点」处获取):"
    while :; do
        ask ep "面板地址 endpoint (如 https://status.example.com)" ""
        ask tk "节点密钥 token" "" hide
        [ -n "$ep" ] && [ -n "$tk" ] && break
        error "面板地址与密钥均不能为空，请重新输入"
    done
    KOMARI_ENDPOINT="$ep"; KOMARI_TOKEN="$tk"
    save_config

    if komari_run_installer "$ep" "$tk"; then
        sleep 1
        if systemctl is-active --quiet "$KOMARI_UNIT" 2>/dev/null; then
            success "komari-agent 安装成功，服务运行中"
            add_action "komari-agent 已安装"
        else
            warn "komari-agent 已安装但服务未运行，请执行「重启服务」或查看日志排查"
        fi
    else
        error "komari-agent 安装失败，请检查网络后重试"
    fi
}

komari_do_update() {
    local ep="${KOMARI_ENDPOINT:-}" tk="${KOMARI_TOKEN:-}"
    if [ -z "$ep" ] || [ -z "$tk" ]; then
        warn "未找到已保存的面板配置 (可能此前为手动安装)，请重新输入:"
        ask ep "面板地址 endpoint" ""
        ask tk "节点密钥 token" "" hide
        [ -z "$ep" ] || [ -z "$tk" ] && { error "面板地址与密钥不能为空，已取消"; return; }
        KOMARI_ENDPOINT="$ep"; KOMARI_TOKEN="$tk"; save_config
    fi
    info "官方脚本会自动卸载旧版并无损安装最新版 (配置保留) ..."
    if komari_run_installer "$ep" "$tk"; then
        success "komari-agent 更新完成: $(komari_local_ver)"
        add_action "komari-agent 已更新"
    else
        error "komari-agent 更新失败"
    fi
}

komari_do_restart() {
    systemctl restart "$KOMARI_UNIT" 2>/dev/null
    sleep 1
    if systemctl is-active --quiet "$KOMARI_UNIT" 2>/dev/null; then
        success "komari-agent 已重启，服务运行中"
    else
        error "重启后服务未运行，请查看日志排查"
    fi
}

komari_do_logs() {
    echo ""
    journalctl -u "$KOMARI_UNIT" -n 50 --no-pager 2>/dev/null | tail -20
    echo ""
}

komari_do_uninstall() {
    confirm "确认卸载 komari-agent? 此操作会删除程序与服务 (不可恢复)" N || { info "已取消"; return; }
    systemctl stop "$KOMARI_UNIT" 2>/dev/null
    systemctl disable "$KOMARI_UNIT" 2>/dev/null
    rm -f /etc/systemd/system/komari-agent.service
    systemctl daemon-reload 2>/dev/null
    rm -rf /opt/komari
    KOMARI_ENDPOINT=""; KOMARI_TOKEN=""; save_config
    success "komari-agent 已卸载"
    add_action "komari-agent 已卸载"
}

# ============================================================
#  组件二: Docker + xboard-node
# ============================================================
docker_installed() { command -v docker >/dev/null 2>&1; }

docker_do_install() {
    info "正在使用官方脚本安装 Docker ..."
    if curl -fsSL https://get.docker.com | sh; then
        systemctl enable --now docker >/dev/null 2>&1
        success "Docker 安装完成"
    else
        error "Docker 安装失败，请检查网络后重试"
        return 1
    fi
}

# 查找 xboard-node 容器 (优先按名称, 兼容按镜像查找)
xboard_container_id() {
    local id
    id=$(docker ps -a --format '{{.ID}}\t{{.Names}}' 2>/dev/null \
        | awk -F'\t' -v n="$XBOARD_NAME" '$2==n {print $1; exit}')
    [ -z "$id" ] && id=$(docker ps -a --format '{{.ID}}\t{{.Image}}' 2>/dev/null \
        | awk -F'\t' '$2 ~ /xboard-node/ {print $1; exit}')
    echo "$id"
}

# 读取容器环境变量值
xboard_env() {
    docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$1" 2>/dev/null \
        | grep -m1 "^$2=" | cut -d= -f2-
}

xboard_run_container() {
    local api="$1" key="$2" nid="$3"
    docker run -d --restart=always --network=host \
        --name "$XBOARD_NAME" \
        -e apiHost="$api" \
        -e apiKey="$key" \
        -e nodeID="$nid" \
        "$XBOARD_IMAGE"
}

xboard_do_install() {
    local api key nid
    info "请填写 xboard-node 节点信息 (在 Xboard 面板「节点管理」处获取):"
    while :; do
        ask api "面板地址 apiHost (如 https://panel.example.com)" ""
        ask key "API 密钥 apiKey" "" hide
        ask nid "节点 ID nodeID" ""
        [ -n "$api" ] && [ -n "$key" ] && [ -n "$nid" ] && break
        error "三项信息均不能为空，请重新输入"
    done
    XBOARD_API_HOST="$api"; XBOARD_API_KEY="$key"; XBOARD_NODE_ID="$nid"
    save_config

    info "正在拉取镜像并创建容器 ..."
    if xboard_run_container "$api" "$key" "$nid" >/dev/null; then
        success "xboard-node 容器已创建并启动 (容器名: $XBOARD_NAME)"
        add_action "xboard-node 已安装 (节点 ID: $nid)"
    else
        error "xboard-node 容器创建失败，请检查 Docker 与网络"
    fi
}

xboard_do_update() {
    local cid old new api key nid
    cid=$(xboard_container_id)
    [ -z "$cid" ] && { error "未找到 xboard-node 容器"; return; }

    info "正在拉取最新镜像以检查更新 ..."
    old=$(docker inspect --format '{{.Image}}' "$cid" 2>/dev/null)
    if ! docker pull "$XBOARD_IMAGE" >/dev/null 2>&1; then
        error "镜像拉取失败，请检查网络 (ghcr.io 可能需要代理)"
        return
    fi
    new=$(docker image inspect --format '{{.Id}}' "$XBOARD_IMAGE" 2>/dev/null)

    if [ "$old" = "$new" ]; then
        success "镜像已是最新，无需更新"
        return
    fi

    info "发现新镜像，将重建容器完成更新 (配置自动继承)"
    confirm "是否立即更新 xboard-node？" Y || { info "已取消"; return; }

    api=$(xboard_env "$cid" apiHost); key=$(xboard_env "$cid" apiKey); nid=$(xboard_env "$cid" nodeID)
    api="${api:-$XBOARD_API_HOST}"; key="${key:-$XBOARD_API_KEY}"; nid="${nid:-$XBOARD_NODE_ID}"
    if [ -z "$api" ] || [ -z "$key" ] || [ -z "$nid" ]; then
        warn "无法从旧容器读取完整配置，请手动补充:"
        [ -z "$api" ] && ask api "面板地址 apiHost" ""
        [ -z "$key" ] && ask key "API 密钥 apiKey" "" hide
        [ -z "$nid" ] && ask nid "节点 ID nodeID" ""
    fi
    XBOARD_API_HOST="$api"; XBOARD_API_KEY="$key"; XBOARD_NODE_ID="$nid"
    save_config

    docker rm -f "$cid" >/dev/null 2>&1
    if xboard_run_container "$api" "$key" "$nid" >/dev/null; then
        success "xboard-node 已更新至最新镜像"
        add_action "xboard-node 已更新"
    else
        error "容器重建失败！请手动执行 docker run 检查"
    fi
}

xboard_do_restart() {
    local cid
    cid=$(xboard_container_id)
    [ -z "$cid" ] && { error "未找到 xboard-node 容器"; return; }
    docker restart "$cid" >/dev/null 2>&1 && success "xboard-node 容器已重启"
}

xboard_do_logs() {
    local cid
    cid=$(xboard_container_id)
    [ -z "$cid" ] && { error "未找到 xboard-node 容器"; return; }
    echo ""
    docker logs --tail 20 "$cid" 2>&1
    echo ""
}

xboard_do_uninstall() {
    local cid
    cid=$(xboard_container_id)
    [ -z "$cid" ] && { error "未找到 xboard-node 容器"; return; }
    confirm "确认删除 xboard-node 容器?" N || { info "已取消"; return; }
    docker rm -f "$cid" >/dev/null 2>&1
    success "xboard-node 容器已删除 (Docker 本身保留)"
    if confirm "是否同时删除镜像 ${XBOARD_IMAGE} ?" N; then
        docker rmi "$XBOARD_IMAGE" >/dev/null 2>&1 && success "镜像已删除"
    fi
    XBOARD_API_HOST=""; XBOARD_API_KEY=""; XBOARD_NODE_ID=""; save_config
    add_action "xboard-node 已卸载"
}

# ============================================================
#  组件三: fail2ban
# ============================================================
f2b_installed() { command -v fail2ban-client >/dev/null 2>&1; }

f2b_do_install() {
    local bantime findtime maxretry ignoreip sshd_on
    info "fail2ban 配置 (直接回车使用默认值):"
    ask bantime  "封禁时长 bantime (如 10m / 1h / 1d)" "1h"
    ask findtime "检测窗口 findtime (窗口内失败次数达标即封禁)" "10m"
    ask maxretry "最大失败次数 maxretry" "5"
    ask ignoreip "白名单 ignoreip (空格分隔, 永不封禁)" "127.0.0.1/8 ::1"
    if confirm "是否启用 sshd 防护 (封禁 SSH 暴力破解)？" Y; then
        sshd_on=true
    else
        sshd_on=false
    fi

    info "正在安装 fail2ban ..."
    case "$PKG" in
        apt)
            apt-get update -qq >/dev/null 2>&1
            apt-get install -y fail2ban python3-systemd >/dev/null 2>&1 || apt-get install -y fail2ban >/dev/null 2>&1
            ;;
        dnf)
            dnf install -y epel-release >/dev/null 2>&1
            dnf install -y fail2ban >/dev/null 2>&1
            ;;
        yum)
            yum install -y epel-release >/dev/null 2>&1
            yum install -y fail2ban >/dev/null 2>&1
            ;;
    esac

    if ! f2b_installed; then
        error "fail2ban 安装失败，请检查软件源 (RHEL 系需 EPEL 源)"
        return
    fi

    # 写入 jail.local (不会被软件包升级覆盖)
    if [ -f /etc/fail2ban/jail.local ]; then
        cp -a /etc/fail2ban/jail.local "/etc/fail2ban/jail.local.bak.$(date +%Y%m%d%H%M%S)"
        warn "检测到已有 jail.local，已备份为 jail.local.bak.*"
    fi
    {
        echo "# 由 node-manager.sh 生成于 $(date '+%Y-%m-%d %H:%M:%S')"
        echo "[DEFAULT]"
        echo "bantime  = ${bantime}"
        echo "findtime = ${findtime}"
        echo "maxretry = ${maxretry}"
        echo "ignoreip = ${ignoreip}"
        echo ""
        if [ "$sshd_on" = "true" ]; then
            echo "[sshd]"
            echo "enabled = true"
            # Debian 12+ / 现代发行版默认无 auth.log, 需从 journald 读取
            echo "backend = systemd"
        fi
    } > /etc/fail2ban/jail.local

    systemctl enable --now fail2ban >/dev/null 2>&1
    sleep 1
    if systemctl is-active --quiet fail2ban; then
        success "fail2ban 安装并启动成功 (bantime=${bantime}, maxretry=${maxretry})"
        [ "$sshd_on" = "true" ] && success "sshd 防护已启用"
        add_action "fail2ban 已安装 (bantime=${bantime}, maxretry=${maxretry})"
    else
        error "fail2ban 服务启动失败，请执行「查看日志」排查配置"
    fi
}

f2b_update_available() {
    case "$PKG" in
        apt)
            apt-get update -qq >/dev/null 2>&1
            apt list --upgradable 2>/dev/null | grep -qE '^fail2ban/'
            ;;
        dnf)
            dnf check-update -q fail2ban >/dev/null 2>&1; [ $? -eq 100 ]
            ;;
        yum)
            yum check-update -q fail2ban >/dev/null 2>&1; [ $? -eq 100 ]
            ;;
    esac
}

f2b_do_update() {
    info "正在通过系统包管理器升级 fail2ban (jail.local 配置不会丢失) ..."
    case "$PKG" in
        apt) apt-get install -y --only-upgrade fail2ban >/dev/null 2>&1 ;;
        dnf) dnf update -y fail2ban >/dev/null 2>&1 ;;
        yum) yum update -y fail2ban >/dev/null 2>&1 ;;
    esac
    systemctl restart fail2ban 2>/dev/null
    success "fail2ban 已升级并重启"
    add_action "fail2ban 已更新"
}

f2b_do_restart() {
    systemctl restart fail2ban 2>/dev/null
    sleep 1
    systemctl is-active --quiet fail2ban && success "fail2ban 已重启" || error "fail2ban 启动失败，请查看日志"
}

f2b_do_logs() {
    echo ""
    journalctl -u fail2ban -n 30 --no-pager 2>/dev/null | tail -15
    echo ""
    fail2ban-client status 2>/dev/null
    echo ""
}

f2b_do_uninstall() {
    confirm "确认卸载 fail2ban?" N || { info "已取消"; return; }
    local purge=false
    confirm "是否同时删除配置文件 (/etc/fail2ban) ?" N && purge=true
    case "$PKG" in
        apt)
            if [ "$purge" = "true" ]; then apt-get purge -y fail2ban >/dev/null 2>&1
            else apt-get remove -y fail2ban >/dev/null 2>&1; fi
            ;;
        dnf) dnf remove -y fail2ban >/dev/null 2>&1 ;;
        yum) yum remove -y fail2ban >/dev/null 2>&1 ;;
    esac
    [ "$purge" = "true" ] && rm -rf /etc/fail2ban
    success "fail2ban 已卸载"
    add_action "fail2ban 已卸载"
}

# ============================================================
#  组件四: IP-Sentinel (可选, 官方交互脚本部署)
# ============================================================
ips_installed() { [ -d "$IPS_DIR" ]; }

ips_local_ver() {
    local f v
    for f in "$IPS_DIR/config.conf" "$IPS_DIR/version.txt" "$IPS_DIR/core/version"; do
        [ -f "$f" ] || continue
        v=$(grep -m1 -oE '([0-9]+\.){2}[0-9]+' "$f" 2>/dev/null)
        [ -n "$v" ] && { echo "$v"; return; }
    done
    echo "未知"
}

ips_remote_ver() {
    gh_get "$IPS_VERSION_URL" | grep -m1 '^AGENT_VERSION=' | cut -d= -f2 | tr -d '[:space:]'
}

# 安装 / 更新统一走官方交互脚本 (官方自带配置继承与无损覆盖)
ips_run_official() {
    info "即将运行 IP-Sentinel 官方安装脚本 (交互式) ..."
    info "全新安装请按脚本提示选择网关并输入 Chat ID; 升级时一路回车即可自动继承配置"
    echo ""
    bash -c "$(curl -fsSL "$IPS_INSTALL_URL")"
}

ips_do_install() {
    ips_run_official
    if ips_installed; then
        success "IP-Sentinel 部署完成"
        add_action "IP-Sentinel 已安装"
        info "提示: 安装后需将收到的 #REGISTER# 暗号转发给 Telegram 机器人完成激活"
    else
        warn "未检测到 /opt/ip_sentinel，安装可能被中断或取消"
    fi
}

ips_do_update() {
    info "官方脚本会自动识别旧版本并进行无损热升级 (配置/数据保留) ..."
    ips_run_official
    success "IP-Sentinel 更新流程结束: $(ips_local_ver)"
    add_action "IP-Sentinel 已更新"
}

ips_do_restart() {
    systemctl restart ip-sentinel-agent-daemon.service 2>/dev/null
    systemctl restart ip-sentinel-runner.timer ip-sentinel-updater.timer ip-sentinel-report.timer 2>/dev/null
    sleep 1
    success "IP-Sentinel 服务/定时器已重启"
}

ips_do_logs() {
    echo ""
    journalctl -t ip-sentinel -n 30 --no-pager 2>/dev/null | tail -15 \
        || journalctl -u ip-sentinel-runner -n 30 --no-pager 2>/dev/null | tail -15
    echo ""
}

ips_do_uninstall() {
    confirm "确认卸载 IP-Sentinel?" N || { info "已取消"; return; }
    if [ -f "$IPS_DIR/core/uninstall.sh" ]; then
        info "调用官方卸载脚本 (交互式) ..."
        bash "$IPS_DIR/core/uninstall.sh"
        add_action "IP-Sentinel 已卸载"
    else
        warn "未找到官方卸载脚本 ($IPS_DIR/core/uninstall.sh)"
        info "可重新运行官方安装脚本，在菜单中选择 [2] 一键卸载"
    fi
}

# ============================================================
#  状态面板
# ============================================================
show_status_panel() {
    local k_st k_ver k_svc x_st x_ver x_svc f_st f_ver f_svc i_st i_ver i_svc
    local cid

    if komari_installed; then
        k_st="已安装"; k_ver=$(komari_local_ver); k_svc=$(svc_state "$KOMARI_UNIT")
    else
        k_st="未安装"; k_ver="-"; k_svc="-"
    fi

    if docker_installed; then
        cid=$(xboard_container_id)
        if [ -n "$cid" ]; then
            x_st="已安装"
            x_ver=$(docker inspect --format '{{.Image}}' "$cid" 2>/dev/null | cut -c8-19)
            x_svc=$(docker inspect --format '{{.State.Status}}' "$cid" 2>/dev/null)
        else
            x_st="未安装"; x_ver="-"; x_svc="-"
        fi
    else
        x_st="无Docker"; x_ver="-"; x_svc="-"
    fi

    if f2b_installed; then
        f_st="已安装"; f_ver=$(fail2ban-client --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
        f_ver="${f_ver:-未知}"; f_svc=$(svc_state fail2ban)
    else
        f_st="未安装"; f_ver="-"; f_svc="-"
    fi

    if ips_installed; then
        i_st="已安装"; i_ver=$(ips_local_ver)
        i_svc=$(systemctl is-active ip-sentinel-runner.timer 2>/dev/null)
        [ "$i_svc" = "active" ] && i_svc="定时器运行中" || i_svc="${i_svc:-未知}"
    else
        i_st="未安装"; i_ver="-"; i_svc="-"
    fi

    echo ""
    echo -e "${BOLD}  ┌─────────────────┬──────────┬──────────────┬──────────────┐${NC}"
    echo -e "${BOLD}  │ 组件            │ 安装状态 │ 版本         │ 服务状态     │${NC}"
    echo -e "${BOLD}  ├─────────────────┼──────────┼──────────────┼──────────────┤${NC}"
    printf "  │ %-15s │ %-8s │ %-12s │ %-12s │\n" "komari-agent"   "$k_st" "$k_ver" "$k_svc"
    printf "  │ %-15s │ %-8s │ %-12s │ %-12s │\n" "xboard-node"    "$x_st" "$x_ver" "$x_svc"
    printf "  │ %-15s │ %-8s │ %-12s │ %-12s │\n" "fail2ban"       "$f_st" "$f_ver" "$f_svc"
    printf "  │ %-15s │ %-8s │ %-12s │ %-12s │\n" "IP-Sentinel"    "$i_st" "$i_ver" "$i_svc"
    echo -e "${BOLD}  └─────────────────┴──────────┴──────────────┴──────────────┘${NC}"
}

# ============================================================
#  已安装组件管理菜单 (循环直到跳过/卸载)
# ============================================================
# installed_menu 标题 默认项默认文案 更新函数 重启函数 日志函数 卸载函数
installed_menu() {
    local title="$1" def="$2" def_txt="$3" f_upd="$4" f_rst="$5" f_log="$6" f_un="$7"
    local c
    while true; do
        echo ""
        echo -e "  ${BOLD}管理 [${title}]${NC}"
        echo "    1) 更新 / 修复      2) 重启服务"
        echo "    3) 查看日志         4) 卸载"
        echo "    5) 跳过"
        read -rp "  请选择操作 (直接回车 = ${def_txt}): " c
        c="${c:-$def}"
        case "$c" in
            1) "$f_upd" ;;
            2) "$f_rst" ;;
            3) "$f_log" ;;
            4) "$f_un"; break ;;
            5) break ;;
            *) warn "无效选项，请输入 1-5" ;;
        esac
    done
}

# ============================================================
#  向导流程: 逐项检测 → 安装 / 检查更新 → 管理
# ============================================================
flow_komari() {
    section "[1/4] Komari Agent (监控探针)"
    if ! komari_installed; then
        warn "未检测到 komari-agent"
        if confirm "是否现在安装 komari-agent？" Y; then
            komari_do_install
        else
            info "已跳过 komari-agent"
        fi
    else
        local lv rv
        lv=$(komari_local_ver)
        info "已安装 komari-agent，本地版本: ${lv}"
        local def=5 def_txt="跳过"
        rv=$(komari_remote_ver)
        if [ -n "$rv" ] && [ "$lv" != "未知" ] && version_newer "$rv" "$lv"; then
            warn "发现新版本: ${lv} → ${rv}"
            def=1; def_txt="更新"
        elif [ "$lv" = "未知" ]; then
            warn "无法确定本地版本 (可能为手动安装)，可选 1 重新部署以修复/升级"
        else
            success "已是最新版本${rv:+ (最新: $rv)}"
        fi
        installed_menu "komari-agent" "$def" "$def_txt" \
            komari_do_update komari_do_restart komari_do_logs komari_do_uninstall
    fi
}

flow_xboard() {
    section "[2/4] Docker + xboard-node (Xboard 节点)"
    if ! docker_installed; then
        warn "未检测到 Docker"
        if confirm "xboard-node 依赖 Docker，是否安装 Docker？" Y; then
            docker_do_install || { error "Docker 安装失败，跳过 xboard-node"; return; }
        else
            info "已跳过 (未安装 Docker，无法部署 xboard-node)"
            return
        fi
    fi

    local cid
    cid=$(xboard_container_id)
    if [ -z "$cid" ]; then
        warn "未检测到 xboard-node 容器"
        if confirm "是否现在安装 xboard-node？" Y; then
            xboard_do_install
        else
            info "已跳过 xboard-node"
        fi
    else
        local api nid state
        api=$(xboard_env "$cid" apiHost)
        nid=$(xboard_env "$cid" nodeID)
        state=$(docker inspect --format '{{.State.Status}}' "$cid" 2>/dev/null)
        info "已安装 xboard-node 容器 (状态: ${state})"
        info "面板: ${api:-未读取到}   节点ID: ${nid:-未读取到}   密钥: $(mask_key "$(xboard_env "$cid" apiKey)")"
        info "更新检查需要拉取最新镜像，将在选择「1) 更新」时自动执行"
        installed_menu "xboard-node" 5 "跳过" \
            xboard_do_update xboard_do_restart xboard_do_logs xboard_do_uninstall
    fi
}

flow_fail2ban() {
    section "[3/4] fail2ban (防暴力破解)"
    if ! f2b_installed; then
        warn "未检测到 fail2ban"
        if confirm "是否现在安装 fail2ban？" Y; then
            f2b_do_install
        else
            info "已跳过 fail2ban"
        fi
    else
        info "已安装 fail2ban"
        local def=5 def_txt="跳过"
        info "正在同步软件源检查更新 ..."
        if f2b_update_available; then
            warn "发现 fail2ban 可升级版本"
            def=1; def_txt="更新"
        else
            success "已是最新版本"
        fi
        installed_menu "fail2ban" "$def" "$def_txt" \
            f2b_do_update f2b_do_restart f2b_do_logs f2b_do_uninstall
    fi
}

flow_ipsentinel() {
    section "[4/4] IP-Sentinel (可选组件)"
    if ! ips_installed; then
        warn "未检测到 IP-Sentinel"
        info "IP-Sentinel 用于 IP 养护/纠偏 (官方交互脚本部署, Telegram 激活)"
        if confirm "是否安装 IP-Sentinel？(可选)" N; then
            ips_do_install
        else
            info "已跳过 IP-Sentinel"
        fi
    else
        local lv rv
        lv=$(ips_local_ver)
        info "已安装 IP-Sentinel，本地版本: ${lv}"
        local def=5 def_txt="跳过"
        rv=$(ips_remote_ver)
        if [ -n "$rv" ] && [ "$lv" != "未知" ] && version_newer "$rv" "$lv"; then
            warn "发现新版本: ${lv} → ${rv}"
            def=1; def_txt="更新"
        elif [ "$lv" = "未知" ]; then
            warn "无法确定本地版本，可选 1 运行官方脚本修复/升级"
        else
            success "已是最新版本${rv:+ (最新: $rv)}"
        fi
        installed_menu "IP-Sentinel" "$def" "$def_txt" \
            ips_do_update ips_do_restart ips_do_logs ips_do_uninstall
    fi
}

# ============================================================
#  主流程
# ============================================================
show_usage() {
    echo "用法: sudo bash node-manager.sh"
    echo "  节点服务器一键管理脚本 (一次性向导式)"
    echo "  依次检测并部署: komari-agent / Docker+xboard-node / fail2ban / IP-Sentinel"
    echo "  已安装组件自动检查更新, 并可选择 更新/重启/日志/卸载"
}

main() {
    case "${1:-}" in
        -h|--help) show_usage; exit 0 ;;
    esac

    require_root
    detect_env
    load_config

    echo ""
    echo -e "${BOLD}${GREEN}=================================================${NC}"
    echo -e "${BOLD}${GREEN}       节点服务器一键管理脚本${NC}"
    echo -e "${BOLD}${GREEN}   komari / xboard-node / fail2ban / IP-Sentinel${NC}"
    echo -e "${BOLD}${GREEN}=================================================${NC}"

    show_status_panel

    flow_komari
    flow_xboard
    flow_fail2ban
    flow_ipsentinel

    section "本次操作汇总"
    if [ ${#ACTIONS[@]} -eq 0 ]; then
        info "本次未执行任何变更操作"
    else
        local a
        for a in "${ACTIONS[@]}"; do
            echo -e "  ${GREEN}✔${NC} $a"
        done
    fi

    show_status_panel

    echo ""
    info "配置已保存至 ${CONF_FILE} (更新时自动复用, 无需重复输入)"
    info "重新运行本脚本即可再次进入向导 (检查更新 / 管理 / 卸载)"
    echo ""
}

main "$@"
