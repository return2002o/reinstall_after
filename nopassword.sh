#!/usr/bin/env bash
# ==============================================================================
# Linux 服务器重装后通用安全加固脚本 V6.0 (reinstall_after)
# 适用系统: Ubuntu 最新 LTS (22.04 / 24.04 / 26.04+) / Debian 12+ (含 --minimal)
# 适用架构: x86_64 / ARM64 (通用各厂商 VPS / 轻量云)
# ==============================================================================

set -u
export DEBIAN_FRONTEND=noninteractive

# --- 颜色与日志 ---
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

info()  { echo -e "${CYAN}[INFO]${NC} $*"; }
ok()    { echo -e "${GREEN}[OK]${NC}   $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC} $*"; }
err()   { echo -e "${RED}[ERR]${NC}  $*"; }

# --- 运行环境检查 ---
if [[ "${EUID}" -ne 0 ]]; then
    err "请以 root 用户运行此脚本！"
    exit 1
fi

if [[ ! -t 0 ]]; then
    err "检测到非交互式终端（请勿使用 curl | bash 管道运行）。"
    echo -e "请先下载再执行: ${CYAN}curl -sSO <脚本URL> && bash nopassword.sh${NC}"
    exit 1
fi

if ! command -v apt-get >/dev/null 2>&1; then
    err "当前仅支持基于 Debian / Ubuntu 的 apt 系统。"
    exit 1
fi

# --- 通用辅助函数 ---
ask_yes_no() {
    local prompt="$1"
    local default="${2:-Y}"
    local hint="[Y/n]"
    [[ "${default^^}" == "N" ]] && hint="[y/N]"

    local answer
    while true; do
        read -r -p "$(echo -e "${CYAN}?${NC} ${prompt} ${hint}: ")" answer
        answer="${answer:-$default}"
        case "${answer^^}" in
            Y|YES) return 0 ;;
            N|NO)  return 1 ;;
            *) warn "请输入 y 或 n" ;;
        esac
    done
}

validate_ssh_key() {
    local key="$1"
    [[ "$key" =~ ^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com)[[:space:]]+[A-Za-z0-9+/=]+ ]]
}

validate_port() {
    local port="$1"
    [[ "$port" =~ ^[0-9]+$ ]] && (( port >= 1 && port <= 65535 ))
}

get_ssh_service() {
    if systemctl list-unit-files 2>/dev/null | grep -q '^ssh\.service'; then
        echo "ssh"
    else
        echo "sshd"
    fi
}

get_recommended_swap() {
    local mem_mb
    mem_mb="$(awk '/MemTotal/ {printf "%d", $2/1024}' /proc/meminfo 2>/dev/null || echo 2048)"
    if (( mem_mb <= 1200 )); then
        echo "2G"
    elif (( mem_mb <= 2500 )); then
        echo "2G"
    elif (( mem_mb <= 4500 )); then
        echo "4G"
    else
        echo "2G"
    fi
}

# ==============================================================================
# 核心模块：交互式收集 SSH 公钥（粘贴 / GitHub / 复用已有）
# ==============================================================================
COLLECTED_KEYS=()

collect_ssh_keys() {
    COLLECTED_KEYS=()
    local existing_count=0
    if [[ -s /root/.ssh/authorized_keys ]]; then
        existing_count="$(grep -Ec '^(ssh-|ecdsa-|sk-)' /root/.ssh/authorized_keys 2>/dev/null || echo 0)"
    fi

    echo -e "\n${BOLD}--- 配置 SSH 公钥 ---${NC}"
    if (( existing_count > 0 )); then
        info "检测到 /root/.ssh/authorized_keys 已有 ${existing_count} 把有效公钥。"
    fi

    echo "  1) 手动粘贴公钥（可连续追加多把）"
    echo "  2) 从 GitHub 账号拉取公钥 (github.com/<用户名>.keys)"
    if (( existing_count > 0 )); then
        echo "  3) 直接沿用当前已存在的公钥（不再新增）"
    fi

    local key_mode
    while true; do
        read -r -p "$(echo -e "${CYAN}?${NC} 选择公钥导入方式 [默认 1]: ")" key_mode
        key_mode="${key_mode:-1}"

        case "$key_mode" in
            1)
                local input_key=""
                while true; do
                    read -r -p "$(echo -e "${CYAN}?${NC} 请粘贴 SSH 公钥 (如 ssh-ed25519 AAAAC3...): ")" input_key
                    input_key="$(echo "$input_key" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
                    if validate_ssh_key "$input_key"; then
                        COLLECTED_KEYS+=("$input_key")
                        ok "公钥格式校验通过。"
                        if ! ask_yes_no "是否再追加一把备用公钥？" "N"; then
                            break 2
                        fi
                    else
                        err "公钥格式无效！必须以 ssh-ed25519 / ssh-rsa / ecdsa-sha2-... 开头。"
                    fi
                done
                ;;
            2)
                local gh_user=""
                read -r -p "$(echo -e "${CYAN}?${NC} 请输入 GitHub 用户名: ")" gh_user
                gh_user="$(echo "$gh_user" | tr -d '[:space:]')"
                if [[ -z "$gh_user" ]]; then
                    err "用户名不能为空。"
                    continue
                fi
                info "正在从 https://github.com/${gh_user}.keys 拉取公钥..."
                local fetched_keys
                if ! fetched_keys="$(curl -fsSL --connect-timeout 10 "https://github.com/${gh_user}.keys" 2>/dev/null)"; then
                    err "拉取失败，请检查网络或用户名是否正确，或改用手动粘贴。"
                    continue
                fi
                local line valid_cnt=0
                while IFS= read -r line; do
                    line="$(echo "$line" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
                    if validate_ssh_key "$line"; then
                        COLLECTED_KEYS+=("$line")
                        ((valid_cnt++))
                    fi
                done <<< "$fetched_keys"
                if (( valid_cnt > 0 )); then
                    ok "成功拉取并校验 ${valid_cnt} 把有效公钥。"
                    break
                else
                    err "该 GitHub 账号下未获取到有效公钥。"
                fi
                ;;
            3)
                if (( existing_count > 0 )); then
                    ok "将沿用现有的 ${existing_count} 把公钥。"
                    break
                else
                    warn "当前没有已存在的公钥，请选择 1 或 2。"
                fi
                ;;
            *)
                warn "无效选择。"
                ;;
        esac
    done
}

# ==============================================================================
# 核心模块：SSH 深度清洗与加固（递归处理 sshd_config.d 及所有子目录）
# ==============================================================================
apply_ssh_hardening() {
    local ssh_port="$1"
    local ssh_svc
    ssh_svc="$(get_ssh_service)"

    info "写入并校验 /root/.ssh/authorized_keys..."
    mkdir -p /root/.ssh
    chmod 700 /root/.ssh
    touch /root/.ssh/authorized_keys
    chmod 600 /root/.ssh/authorized_keys

    local added=0 k
    for k in "${COLLECTED_KEYS[@]}"; do
        if ! grep -qF "$k" /root/.ssh/authorized_keys; then
            echo "$k" >> /root/.ssh/authorized_keys
            ((added++))
        fi
    done

    local total_valid
    total_valid="$(grep -Ec '^(ssh-|ecdsa-|sk-)' /root/.ssh/authorized_keys 2>/dev/null || echo 0)"
    if (( total_valid == 0 )); then
        err "authorized_keys 中无任何有效公钥，为防止锁死已中止 SSH 加固！"
        return 1
    fi
    ok "公钥就绪（新增 ${added} 把，当前共 ${total_valid} 把有效公钥）。"

    # 1. 完整备份原配置到独立备份目录（避免在 sshd_config.d 内产生残余文件）
    local backup_dir="/var/backups/ssh-hardening-$(date +%F_%H%M%S)"
    mkdir -p "$backup_dir"
    cp -a /etc/ssh/sshd_config "$backup_dir/"
    [[ -d /etc/ssh/sshd_config.d ]] && cp -a /etc/ssh/sshd_config.d "$backup_dir/"
    info "原 SSH 配置已备份至: ${backup_dir}"

    mkdir -p /etc/ssh/sshd_config.d /run/sshd
    chmod 0755 /run/sshd

    # 2. 递归清洗主文件与 sshd_config.d（含所有子目录）中的冲突认证/端口配置
    local target_conf="/etc/ssh/sshd_config.d/00-nopassword-hardening.conf"
    local conflict_regex='^[[:space:]]*(PasswordAuthentication|KbdInteractiveAuthentication|ChallengeResponseAuthentication|PermitRootLogin|PubkeyAuthentication|AuthenticationMethods|PermitEmptyPasswords|Port)[[:space:]]+'

    local scan_files=("/etc/ssh/sshd_config")
    local f
    while IFS= read -r -d '' f; do
        [[ "$f" == "$target_conf" ]] && continue
        scan_files+=("$f")
    done < <(find /etc/ssh/sshd_config.d -type f -name '*.conf' -print0 2>/dev/null)

    local cleaned_files=0
    for f in "${scan_files[@]}"; do
        if grep -Eiq "$conflict_regex" "$f" 2>/dev/null; then
            sed -i -E "s/^([[:space:]]*(PasswordAuthentication|KbdInteractiveAuthentication|ChallengeResponseAuthentication|PermitRootLogin|PubkeyAuthentication|AuthenticationMethods|PermitEmptyPasswords|Port)[[:space:]]+)/# [nopassword-disabled] \1/I" "$f"
            info "已清理冲突配置项: ${f}"
            ((cleaned_files++))
        fi
    done

    # 3. 确保主配置顶部加载 /etc/ssh/sshd_config.d/*.conf
    if ! grep -Eiq '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/\*\.conf' /etc/ssh/sshd_config; then
        sed -i '1i Include /etc/ssh/sshd_config.d/*.conf' /etc/ssh/sshd_config
    fi

    # 4. 写入最高优先级加固配置 (00- 前缀确保 OpenSSH 首个匹配优先权)
    cat << EOF > "$target_conf"
# === 由 nopassword.sh V6.0 自动生成 ===
Port ${ssh_port}
PermitRootLogin prohibit-password
PubkeyAuthentication yes
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitEmptyPasswords no
MaxAuthTries 3
LoginGraceTime 30
ClientAliveInterval 300
ClientAliveCountMax 2
X11Forwarding no
EOF

    # 5. 阻止 cloud-init 在未来重启时重新开启密码登录
    if [[ -d /etc/cloud/cloud.cfg.d ]]; then
        cat << 'EOF' > /etc/cloud/cloud.cfg.d/99-nopassword-disable-pwauth.cfg
# 由 nopassword.sh 生成，防止云端 cloud-init 重启后覆盖 SSH 密码禁用策略
ssh_pwauth: false
EOF
        ok "已写入 cloud-init 防覆盖规则。"
    fi

    # 6. 语法校验与原子回滚保护
    if ! sshd -t; then
        err "sshd -t 语法校验失败！正在从 ${backup_dir} 自动回滚..."
        cp -a "${backup_dir}/sshd_config" /etc/ssh/sshd_config
        rm -rf /etc/ssh/sshd_config.d
        [[ -d "${backup_dir}/sshd_config.d" ]] && cp -a "${backup_dir}/sshd_config.d" /etc/ssh/
        return 1
    fi

    # 7. 兼容 Ubuntu 24.04 / 26.04+ ssh.socket（非 22 端口切回常规 service）
    if [[ "${ssh_port}" != "22" ]] && systemctl list-unit-files 2>/dev/null | grep -q '^ssh\.socket'; then
        systemctl disable --now ssh.socket >/dev/null 2>&1 || true
        systemctl enable "${ssh_svc}.service" >/dev/null 2>&1 || true
    fi

    systemctl daemon-reload
    systemctl restart "${ssh_svc}"

    # 8. 使用 sshd -T 对最终生效策略做终态断言
    local eff_pw eff_key eff_port
    eff_pw="$(sshd -T 2>/dev/null | awk '$1=="passwordauthentication"{print $2}')"
    eff_key="$(sshd -T 2>/dev/null | awk '$1=="pubkeyauthentication"{print $2}')"
    eff_port="$(sshd -T 2>/dev/null | awk '$1=="port"{print $2; exit}')"

    if [[ "$eff_pw" == "no" && "$eff_key" == "yes" && "$eff_port" == "$ssh_port" ]]; then
        ok "SSH 深度加固校验通过（端口: ${eff_port} | 密码登录: no | 密钥登录: yes | 清理文件: ${cleaned_files} 个）。"
    else
        warn "SSH 终态断言异常！实际生效: port=${eff_port}, passwordauthentication=${eff_pw}, pubkeyauthentication=${eff_key}"
        warn "请检查 /etc/ssh/ 下是否存在非 .conf 后缀的自定义 Include 文件。"
    fi
}

# ==============================================================================
# 功能 1：全套初始化安全加固
# ==============================================================================
run_full_hardening() {
    local os_pretty mem_total_mb rec_swap
    os_pretty="$(. /etc/os-release 2>/dev/null && echo "${PRETTY_NAME:-Unknown Linux}")"
    mem_total_mb="$(awk '/MemTotal/ {printf "%d", $2/1024}' /proc/meminfo 2>/dev/null || echo 0)"
    rec_swap="$(get_recommended_swap)"

    echo -e "\n${BOLD}========== 环境检测 ==========${NC}"
    echo -e "  系统版本 : ${GREEN}${os_pretty}${NC}"
    echo -e "  架构/内核: ${GREEN}$(uname -m) / $(uname -r)${NC}"
    echo -e "  物理内存 : ${GREEN}${mem_total_mb} MB${NC}"

    # 1. 公钥收集
    collect_ssh_keys

    # 2. SSH 端口
    echo -e "\n${BOLD}--- 配置网络与防火墙 ---${NC}"
    local SSH_PORT="22" input_port=""
    read -r -p "$(echo -e "${CYAN}?${NC} SSH 端口 (直接回车保持默认 22): ")" input_port
    if [[ -n "$input_port" ]]; then
        if validate_port "$input_port"; then
            SSH_PORT="$input_port"
        else
            warn "端口无效，回退使用默认 22。"
        fi
    fi

    # 3. Web 端口与自定义/临时端口
    local OPEN_WEB=0
    if ask_yes_no "是否放行标准 Web 端口 (80 / 443)？" "Y"; then
        OPEN_WEB=1
    fi

    local EXTRA_PORTS=() input_extra=""
    read -r -p "$(echo -e "${CYAN}?${NC} 额外或临时放行的 TCP 端口 (如 9527 或 9527,8080，直接回车不额外放行): ")" input_extra
    if [[ -n "$input_extra" ]]; then
        local IFS=',' p
        for p in $input_extra; do
            p="$(echo "$p" | tr -d '[:space:]')"
            [[ -z "$p" ]] && continue
            if validate_port "$p"; then
                EXTRA_PORTS+=("$p")
            else
                warn "忽略无效端口: ${p}"
            fi
        done
    fi

    # 4. 系统优化与维护选项
    echo -e "\n${BOLD}--- 系统增强项（按需选择）---${NC}"
    local DO_FAIL2BAN=0 DO_SWAP=0 SWAP_SIZE="$rec_swap"
    local DO_JOURNAL=0 DO_SYSCTL=0 DO_TZ=0 DO_AUTO_UPGRADE=0

    if ask_yes_no "是否安装并启用 Fail2ban (联动 UFW + 递增封禁最长 7 天)？" "Y"; then
        DO_FAIL2BAN=1
    fi

    local default_swap_yn="Y"
    (( mem_total_mb >= 6000 )) && default_swap_yn="N"
    if ask_yes_no "是否配置 Swap 交换分区 (当前内存 ${mem_total_mb}MB，推荐 ${rec_swap})？" "$default_swap_yn"; then
        DO_SWAP=1
        local input_swap=""
        read -r -p "$(echo -e "${CYAN}?${NC} Swap 大小 (如 1G / 2G / 4G，默认 ${rec_swap}): ")" input_swap
        if [[ -n "$input_swap" ]]; then
            if [[ "$input_swap" =~ ^[0-9]+[GgMm]$ ]]; then
                SWAP_SIZE="${input_swap^^}"
            else
                warn "格式无效，使用默认 ${rec_swap}。"
            fi
        fi
    fi

    if ask_yes_no "是否限制 systemd-journald 日志上限为 150MB / 14天？" "Y"; then
        DO_JOURNAL=1
    fi
    if ask_yes_no "是否开启 BBR 拥塞控制与基础防 SYN Flood 内核加固？" "Y"; then
        DO_SYSCTL=1
    fi
    if ask_yes_no "是否将系统时区设为 Asia/Shanghai？" "Y"; then
        DO_TZ=1
    fi
    if ask_yes_no "是否开启系统自动安全补丁更新 (unattended-upgrades)？" "Y"; then
        DO_AUTO_UPGRADE=1
    fi

    # --- 汇总确认 ---
    local port_summary="${SSH_PORT}"
    (( OPEN_WEB == 1 )) && port_summary+=", 80, 443"
    if (( ${#EXTRA_PORTS[@]} > 0 )); then
        port_summary+=", $(IFS=', '; echo "${EXTRA_PORTS[*]}") (自定义/临时)"
    fi

    echo -e "\n${BOLD}========== 配置清单确认 ==========${NC}"
    echo -e "  SSH 认证策略   : ${GREEN}root 仅密钥登录 / 递归禁用所有密码配置 / 端口 ${SSH_PORT}${NC}"
    echo -e "  UFW 放行端口   : ${GREEN}${port_summary}${NC}"
    echo -e "  Fail2ban 防护  : $( (( DO_FAIL2BAN )) && echo -e "${GREEN}开启 (UFW 联动 + 递增封禁)${NC}" || echo "跳过" )"
    echo -e "  Swap 分区      : $( (( DO_SWAP )) && echo -e "${GREEN}${SWAP_SIZE}${NC}" || echo "跳过" )"
    echo -e "  Journald 限额  : $( (( DO_JOURNAL )) && echo -e "${GREEN}150MB / 14天${NC}" || echo "跳过" )"
    echo -e "  BBR + 内核加固 : $( (( DO_SYSCTL )) && echo -e "${GREEN}开启${NC}" || echo "跳过" )"
    echo -e "  时区设置       : $( (( DO_TZ )) && echo -e "${GREEN}Asia/Shanghai${NC}" || echo "跳过" )"
    echo -e "  自动安全更新   : $( (( DO_AUTO_UPGRADE )) && echo -e "${GREEN}开启${NC}" || echo "跳过" )"
    echo -e "${BOLD}==================================${NC}\n"

    if ! ask_yes_no "确认以上配置并开始执行？" "Y"; then
        warn "已取消执行。"
        return 0
    fi

    # --------------------------------------------------------------------------
    # 执行阶段
    # --------------------------------------------------------------------------
    info "1/8 更新软件源并安装所需组件..."
    local pkgs=(curl wget vim unzip ca-certificates tzdata ufw)
    (( DO_FAIL2BAN == 1 )) && pkgs+=(fail2ban python3-systemd)
    (( DO_AUTO_UPGRADE == 1 )) && pkgs+=(unattended-upgrades)

    apt-get update -y
    # 逐项容错安装，防止极个别旧/新源缺少 python3-systemd 导致整体中断
    if ! apt-get install -y "${pkgs[@]}"; then
        warn "批量安装遇到依赖差异，尝试跳过可选包重新安装..."
        apt-get install -y curl wget vim unzip ca-certificates tzdata ufw
        (( DO_FAIL2BAN == 1 )) && apt-get install -y fail2ban || true
        (( DO_FAIL2BAN == 1 )) && apt-get install -y python3-systemd 2>/dev/null || true
        (( DO_AUTO_UPGRADE == 1 )) && apt-get install -y unattended-upgrades || true
    fi
    ok "组件安装完成。"

    # 时区
    if (( DO_TZ == 1 )); then
        info "2/8 设置时区为 Asia/Shanghai..."
        timedatectl set-timezone Asia/Shanghai 2>/dev/null || ln -sf /usr/share/zoneinfo/Asia/Shanghai /etc/localtime
        ok "当前时间: $(date '+%F %T %Z')"
    else
        info "2/8 跳过时区设置。"
    fi

    # Swap（兼容 ext4 / xfs / btrfs）
    if (( DO_SWAP == 1 )); then
        info "3/8 检查并创建 ${SWAP_SIZE} Swap..."
        if swapon --show | grep -q '/'; then
            warn "系统已存在启用的 Swap，跳过创建。"
        else
            local root_fstype swap_mb
            root_fstype="$(df -T / | awk 'NR==2{print $2}')"
            if [[ "$SWAP_SIZE" =~ ^([0-9]+)G$ ]]; then
                swap_mb=$(( BASH_REMATCH[1] * 1024 ))
            else
                swap_mb="${SWAP_SIZE%M}"
            fi

            rm -f /swapfile
            if [[ "$root_fstype" == "btrfs" ]]; then
                truncate -s 0 /swapfile
                chattr +C /swapfile 2>/dev/null || true
                dd if=/dev/zero of=/swapfile bs=1M count="$swap_mb" status=none
            else
                if ! fallocate -l "$SWAP_SIZE" /swapfile 2>/dev/null; then
                    dd if=/dev/zero of=/swapfile bs=1M count="$swap_mb" status=none
                fi
            fi

            chmod 600 /swapfile
            if mkswap /swapfile >/dev/null && swapon /swapfile; then
                if ! grep -q '^/swapfile ' /etc/fstab; then
                    echo '/swapfile none swap sw 0 0' >> /etc/fstab
                fi
                cat << 'EOF' > /etc/sysctl.d/98-swap.conf
vm.swappiness = 10
vm.vfs_cache_pressure = 50
EOF
                sysctl -p /etc/sysctl.d/98-swap.conf >/dev/null 2>&1 || true
                ok "${SWAP_SIZE} Swap 创建并启用成功。"
            else
                rm -f /swapfile
                warn "当前虚拟化环境可能不支持启用 Swapfile，已自动跳过。"
            fi
        fi
    else
        info "3/8 跳过 Swap 配置。"
    fi

    # Journald 限额
    if (( DO_JOURNAL == 1 )); then
        info "4/8 配置 systemd-journald 日志体积上限..."
        mkdir -p /etc/systemd/journald.conf.d
        cat << 'EOF' > /etc/systemd/journald.conf.d/00-size-limit.conf
[Journal]
SystemMaxUse=150M
RuntimeMaxUse=50M
MaxRetentionSec=14day
Compress=yes
EOF
        systemctl restart systemd-journald 2>/dev/null || true
        journalctl --vacuum-size=150M >/dev/null 2>&1 || true
        ok "日志上限已设为 150MB / 14天。"
    else
        info "4/8 跳过日志限额配置。"
    fi

    # BBR 与网络内核加固
    if (( DO_SYSCTL == 1 )); then
        info "5/8 配置网络防攻击参数与 BBR..."
        modprobe tcp_bbr 2>/dev/null || true
        local bbr_block=""
        if sysctl -n net.ipv4.tcp_available_congestion_control 2>/dev/null | grep -qw bbr; then
            bbr_block=$'net.core.default_qdisc = fq\nnet.ipv4.tcp_congestion_control = bbr'
        else
            warn "当前内核不支持 BBR，仅应用基础网络加固参数。"
        fi

        cat << EOF > /etc/sysctl.d/99-security-network.conf
# === 由 nopassword.sh V6.0 生成 ===
${bbr_block}
net.ipv4.tcp_syncookies = 1
net.ipv4.tcp_max_syn_backlog = 2048
net.ipv4.tcp_synack_retries = 2
net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.default.rp_filter = 1
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.default.accept_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.default.send_redirects = 0
net.ipv4.icmp_echo_ignore_broadcasts = 1
EOF
        sysctl --system >/dev/null 2>&1 || true
        ok "内核网络参数已生效。"
    else
        info "5/8 跳过内核网络参数配置。"
    fi

    # SSH 深度加固
    info "6/8 执行 SSH 递归清洗与安全加固..."
    if ! apply_ssh_hardening "$SSH_PORT"; then
        err "SSH 加固失败，已中止后续防火墙启用以防失联。"
        exit 1
    fi

    # UFW 防火墙
    info "7/8 配置 UFW 防火墙白名单..."
    ufw --force reset >/dev/null 2>&1
    ufw default deny incoming >/dev/null
    ufw default allow outgoing >/dev/null

    ufw allow "${SSH_PORT}/tcp" comment 'SSH' >/dev/null
    if (( OPEN_WEB == 1 )); then
        ufw allow 80/tcp comment 'HTTP' >/dev/null
        ufw allow 443/tcp comment 'HTTPS' >/dev/null
    fi
    for p in "${EXTRA_PORTS[@]}"; do
        ufw allow "${p}/tcp" comment 'Custom-Temp' >/dev/null
    done

    ufw --force enable >/dev/null
    ok "UFW 防火墙已启用。"

    # Fail2ban（自动适配 systemd / auto 日志源）
    if (( DO_FAIL2BAN == 1 )); then
        info "8/8 配置 Fail2ban (联动 UFW + 递增封禁)..."
        local f2b_backend="auto"
        if python3 -c 'import systemd.journal' >/dev/null 2>&1; then
            f2b_backend="systemd"
        elif [[ ! -f /var/log/auth.log ]]; then
            warn "未检测到 python3-systemd 且无 /var/log/auth.log，Fail2ban 仍将尝试使用 systemd 后端。"
            f2b_backend="systemd"
        fi

        cat << EOF > /etc/fail2ban/jail.local
[DEFAULT]
ignoreip = 127.0.0.1/8 ::1
backend = ${f2b_backend}
banaction = ufw
banaction_allports = ufw
findtime = 10m
maxretry = 3
bantime = 1h
bantime.increment = true
bantime.factor = 2
bantime.maxtime = 7d

[sshd]
enabled = true
port = ${SSH_PORT}
filter = sshd
mode = aggressive
EOF
        systemctl daemon-reload
        systemctl enable --now fail2ban >/dev/null 2>&1
        systemctl restart fail2ban
        sleep 1
        if fail2ban-client status sshd >/dev/null 2>&1; then
            ok "Fail2ban sshd 监控运行正常 (backend=${f2b_backend})。"
        else
            warn "Fail2ban 启动异常，请运行 journalctl -u fail2ban -n 20 检查。"
        fi
    else
        info "8/8 跳过 Fail2ban 配置。"
    fi

    # 自动安全更新
    if (( DO_AUTO_UPGRADE == 1 )); then
        cat << 'EOF' > /etc/apt/apt.conf.d/20auto-upgrades
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
EOF
        cat << 'EOF' > /etc/apt/apt.conf.d/51unattended-upgrades-local
Unattended-Upgrade::Remove-Unused-Kernel-Packages "true";
Unattended-Upgrade::Remove-Unused-Dependencies "true";
Unattended-Upgrade::Automatic-Reboot "false";
EOF
        systemctl enable --now unattended-upgrades >/dev/null 2>&1 || true
        ok "自动安全补丁更新已启用。"
    fi

    show_security_audit
    echo -e "${YELLOW}====================================================================${NC}"
    echo -e "${RED}${BOLD}⚠️  切勿关闭当前 SSH 会话！${NC}"
    echo -e "1. 请立即新开终端验证密钥登录: ${CYAN}ssh -p ${SSH_PORT} root@服务器IP${NC}"
    echo -e "2. 验证密码已封死: ${CYAN}ssh -p ${SSH_PORT} -o PubkeyAuthentication=no root@服务器IP${NC}"
    echo -e "3. 请确保云厂商外层安全组/防火墙同步仅放行: ${GREEN}${port_summary}${NC}"
    if (( ${#EXTRA_PORTS[@]} > 0 )); then
        echo -e "4. 临时端口使用完毕后，再次运行本脚本选 ${BOLD}[2]${NC} 即可一键收口关闭。"
    fi
    echo -e "5. 若后期跑 Docker，容器端口请绑定 ${GREEN}127.0.0.1${NC} 或仅走容器内网，防止绕过 UFW。"
    echo -e "${YELLOW}====================================================================${NC}\n"
}

# ==============================================================================
# 功能 2：UFW 端口收口与管理（关闭 1Panel 临时端口等）
# ==============================================================================
run_port_manager() {
    while true; do
        echo -e "\n${BOLD}========== UFW 端口管理与收口 ==========${NC}"
        ufw status numbered
        echo ""
        echo "  1) 关闭指定端口 (如收口 1Panel 临时端口 9527)"
        echo "  2) 临时放行新 TCP 端口"
        echo "  0) 返回主菜单"
        local sub
        read -r -p "$(echo -e "${CYAN}?${NC} 请选择 [0-2]: ")" sub
        case "$sub" in
            1)
                local close_port="" ssh_cur_port
                ssh_cur_port="$(sshd -T 2>/dev/null | awk '$1=="port"{print $2; exit}')"
                read -r -p "$(echo -e "${CYAN}?${NC} 输入要关闭的 TCP 端口号 (如 9527): ")" close_port
                if ! validate_port "$close_port"; then
                    err "端口号无效。"
                    continue
                fi
                if [[ "$close_port" == "$ssh_cur_port" ]]; then
                    err "禁止在此处删除当前 SSH 端口 (${ssh_cur_port})，防止失联！"
                    continue
                fi
                if ask_yes_no "确认从 UFW 删除端口 ${close_port}/tcp？" "N"; then
                    ufw delete allow "${close_port}/tcp" 2>/dev/null || true
                    ufw reload >/dev/null 2>&1
                    ok "UFW 已移除 ${close_port}/tcp。"
                    warn "如云厂商控制台外层防火墙也放行了 ${close_port}，请同步删除！"
                fi
                ;;
            2)
                local open_port="" open_comment=""
                read -r -p "$(echo -e "${CYAN}?${NC} 输入要放行的 TCP 端口号: ")" open_port
                if ! validate_port "$open_port"; then
                    err "端口号无效。"
                    continue
                fi
                read -r -p "$(echo -e "${CYAN}?${NC} 备注 (可选，默认 Custom): ")" open_comment
                open_comment="${open_comment:-Custom}"
                ufw allow "${open_port}/tcp" comment "$open_comment" >/dev/null
                ok "已放行 ${open_port}/tcp (${open_comment})。"
                ;;
            0) return 0 ;;
            *) warn "无效选项。" ;;
        esac
    done
}

# ==============================================================================
# 功能 3：仅执行 SSH 密钥追加与密码配置深度清洗
# ==============================================================================
run_ssh_only() {
    echo -e "\n${BOLD}========== 仅加固 SSH（递归清洗密码配置）==========${NC}"
    local cur_port
    cur_port="$(sshd -T 2>/dev/null | awk '$1=="port"{print $2; exit}')"
    cur_port="${cur_port:-22}"

    collect_ssh_keys
    local new_port=""
    read -r -p "$(echo -e "${CYAN}?${NC} SSH 端口 (直接回车保持当前 ${cur_port}): ")" new_port
    new_port="${new_port:-$cur_port}"
    if ! validate_port "$new_port"; then
        warn "端口无效，保持 ${cur_port}。"
        new_port="$cur_port"
    fi

    if apply_ssh_hardening "$new_port"; then
        if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then
            if [[ "$new_port" != "$cur_port" ]]; then
                ufw allow "${new_port}/tcp" comment 'SSH' >/dev/null
                ok "已自动在 UFW 放行新 SSH 端口 ${new_port}/tcp（确认新端口可用后再手动删除旧端口 ${cur_port}）。"
            fi
        fi
        warn "请立刻新开终端测试密钥登录后再关闭当前窗口！"
    fi
}

# ==============================================================================
# 功能 4：安全状态全项体检
# ==============================================================================
show_security_audit() {
    echo -e "\n${BOLD}========== 服务器安全状态体检 ==========${NC}"

    echo -e "${CYAN}▶ 1. SSH 最终生效策略 (sshd -T):${NC}"
    sshd -T 2>/dev/null | grep -E '^(port|permitrootlogin|pubkeyauthentication|passwordauthentication|kbdinteractiveauthentication|authenticationmethods|maxauthtries) ' | sed 's/^/  /'

    echo -e "\n${CYAN}▶ 2. 扫描 /etc/ssh 目录下仍启用密码登录的残留项:${NC}"
    local leftovers
    leftovers="$(grep -rnEi '^[[:space:]]*(PasswordAuthentication|KbdInteractiveAuthentication|ChallengeResponseAuthentication)[[:space:]]+yes' /etc/ssh/sshd_config /etc/ssh/sshd_config.d 2>/dev/null || true)"
    if [[ -z "$leftovers" ]]; then
        echo -e "  ${GREEN}无残留（已全部清理干净）${NC}"
    else
        echo -e "  ${RED}发现残留配置:${NC}"
        echo "$leftovers" | sed 's/^/  /'
    fi

    echo -e "\n${CYAN}▶ 3. UFW 防火墙状态:${NC}"
    if command -v ufw >/dev/null 2>&1; then
        ufw status numbered | sed 's/^/  /'
    else
        echo "  未安装 UFW"
    fi

    echo -e "\n${CYAN}▶ 4. Fail2ban (sshd) 状态:${NC}"
    if command -v fail2ban-client >/dev/null 2>&1 && fail2ban-client status sshd >/dev/null 2>&1; then
        fail2ban-client status sshd | sed 's/^/  /'
    else
        echo "  未运行或未配置"
    fi

    echo -e "\n${CYAN}▶ 5. 系统资源与网络状态:${NC}"
    free -h | sed 's/^/  /'
    echo "  Journald 占用: $(journalctl --disk-usage 2>/dev/null | awk '{print $(NF-1), $NF}')"
    echo "  TCP 拥塞算法 : $(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)"
    echo "  系统当前时间 : $(date '+%F %T %Z')"
    echo ""
}

# ==============================================================================
# 主菜单
# ==============================================================================
main_menu() {
    clear 2>/dev/null || true
    echo -e "${BOLD}=======================================================${NC}"
    echo -e "${BOLD}   Linux 重装后通用安全加固工具 V6.0 (reinstall_after)${NC}"
    echo -e "${BOLD}=======================================================${NC}"
    echo -e "  ${GREEN}1.${NC} 完整初始化安全加固 (SSH深度清洗 / UFW / Fail2ban / Swap / BBR)"
    echo -e "  ${GREEN}2.${NC} UFW 端口管理与收口 (如 1Panel 反代完成后关闭 9527)"
    echo -e "  ${GREEN}3.${NC} 仅执行 SSH 密钥追加与密码配置深度清洗"
    echo -e "  ${GREEN}4.${NC} 查看服务器安全状态体检报告 (含残留配置扫描)"
    echo -e "  ${RED}0.${NC} 退出"
    echo -e "${BOLD}=======================================================${NC}"

    local choice
    read -r -p "请选择操作 [0-4] (默认 1): " choice
    choice="${choice:-1}"

    case "$choice" in
        1) run_full_hardening ;;
        2) run_port_manager ;;
        3) run_ssh_only ;;
        4) show_security_audit ;;
        0) exit 0 ;;
        *) err "无效选项。"; exit 1 ;;
    esac
}

main_menu
