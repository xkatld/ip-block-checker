#!/usr/bin/env bash
set -euo pipefail
umask 077

name=ip-block-checker
dir=/opt/$name
units=/etc/systemd/system
releases=https://github.com/xkatld/ip-block-checker/releases
service=$name.service
timer=$name-update.timer
updater=$name-update.service

fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

latest_version() {
    local url
    url=$(curl -fsSL --proto '=https' --max-time 30 --retry 2 -o /dev/null -w '%{url_effective}' "$releases/latest")
    latest=${url##*/}
    [[ $latest =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail '尚无正式发布版本，或版本号无效。'
}

download() {
    local arch asset base digest
    case $(uname -m) in
        x86_64|amd64) arch=amd64 ;;
        aarch64|arm64) arch=arm64 ;;
        *) fail '仅支持 Linux AMD64 和 ARM64。' ;;
    esac
    asset=$name-linux-$arch
    base=$releases/download/$latest
    curl -fsSL --proto '=https' --max-time 60 --retry 2 "$base/SHA256SUMS" -o "$work/SHA256SUMS"
    digest=$(awk -v file="$asset" '$2 == file {print $1}' "$work/SHA256SUMS")
    [[ $digest =~ ^[0-9a-f]{64}$ ]] || fail '发布包校验信息无效。'
    curl -fsSL --proto '=https' --max-time 180 --retry 2 "$base/$asset" -o "$work/$asset"
    (cd "$work" && printf '%s  %s\n' "$digest" "$asset" | sha256sum -c -) || fail '程序校验失败。'
    install -m 755 "$work/$asset" "$dir/$name.new"
}

ask_port() {
    local listeners
    while true; do
        read -rp '请输入监听端口，默认 8080：' port
        port=${port:-8080}
        if [[ ! $port =~ ^[1-9][0-9]{0,4}$ ]] || (( port > 65535 )); then
            echo '端口范围为 1 至 65535。'
            continue
        fi
        listeners=$(ss -H -ltn "sport = :$port")
        [[ -z $listeners ]] && return 0
        echo "端口 $port 已被占用，请重新选择。"
    done
}

ask_targets() {
    local input
    while true; do
        read -rp '请输入自有目标的公网 IPv4:端口，多项用空格分隔：' input
        if python3 - "$input" > "$work/targets" <<'PY'
import ipaddress
import sys

targets = sys.argv[1].split()
if not targets:
    sys.exit(1)
for target in dict.fromkeys(targets):
    try:
        host, port = target.split(':')
        ip = ipaddress.IPv4Address(host)
        if not ip.is_global or ip.is_multicast or host.startswith('192.0.0.'):
            sys.exit(1)
        if not port.isascii() or not port.isdigit() or not 1 <= int(port) <= 65535:
            sys.exit(1)
    except ValueError:
        sys.exit(1)
    print(f'  - "{ip}:{int(port)}"')
PY
        then
            return 0
        fi
        echo '请填写有效的公网 IPv4 和端口。'
    done
}

write_units() {
    cat > "$work/$service" <<EOF
[Unit]
Description=IP Block Checker
After=network.target

[Service]
DynamicUser=yes
LoadCredential=config.yaml:$dir/config.yaml
WorkingDirectory=/run/credentials/%n
ExecStart=$dir/$name
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=yes
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
    cat > "$work/$updater" <<EOF
[Unit]
Description=Update IP Block Checker
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/bin/bash $dir/install.sh update
EOF
    cat > "$work/$timer" <<EOF
[Unit]
Description=Check IP Block Checker releases

[Timer]
OnBootSec=5min
OnUnitActiveSec=1h
RandomizedDelaySec=120

[Install]
WantedBy=timers.target
EOF
    install -m 644 "$work/$service" "$work/$updater" "$work/$timer" "$units/"
    systemctl daemon-reload
}

ready() {
    local pid attempt
    for attempt in {1..20}; do
        pid=$(systemctl show -p MainPID --value "$service") || return 1
        if [[ $pid =~ ^[1-9][0-9]*$ ]] && ss -Hltnp | grep -F "pid=$pid," >/dev/null; then
            return 0
        fi
        sleep 0.25
    done
    return 1
}

save_version() {
    printf '%s\n' "$latest" > "$dir/version.new"
    mv -f "$dir/version.new" "$dir/version"
}

install_app() {
    local port key
    if [[ -f $dir/version ]]; then
        echo '已安装，直接检查更新。'
        update_app
        return
    fi
    [[ ! -e $dir/config.yaml && ! -e $dir/$name && ! -e $units/$service ]] || fail '发现已有配置或服务，请先检查安装状态。'
    latest_version
    install -d -m 755 "$dir"
    download
    ask_port
    ask_targets
    key=$(python3 -c 'import secrets; print(secrets.token_hex(32))')
    mv -f "$dir/$name.new" "$dir/$name"
    install -m 700 "${BASH_SOURCE[0]}" "$dir/install.sh"
    write_units
    while true; do
        {
            printf 'listen: "0.0.0.0:%s"\napi_key: "%s"\ntimeout_seconds: 6\nallowed_targets:\n' "$port" "$key"
            cat "$work/targets"
        } > "$dir/config.yaml"
        if systemctl restart "$service" && ready; then break; fi
        systemctl stop "$service"
        [[ -n $(ss -H -ltn "sport = :$port") ]] || fail "服务启动失败，请查看 journalctl -u $service"
        echo "端口 $port 已被占用，请重新选择。"
        ask_port
    done
    save_version
    systemctl enable "$service"
    systemctl enable --now "$timer"
    printf '安装完成：%s\n监听地址：0.0.0.0:%s\n接口：POST /check\nAPI Key：%s\n' "$latest" "$port" "$key"
}

update_app() {
    local current
    [[ -f $dir/version && -x $dir/$name && -s $dir/config.yaml ]] || fail '请先安装服务。'
    current=$(<"$dir/version")
    latest_version
    if [[ $current == "$latest" ]] || ! printf '%s\n' "$current" "$latest" | sort -V -C; then
        echo "当前版本 $current，无需更新。"
        return
    fi
    echo "正在更新 $current → $latest"
    download
    ln -f "$dir/$name" "$dir/$name.old"
    mv -f "$dir/$name.new" "$dir/$name"
    if systemctl restart "$service" && ready; then
        save_version
        rm -f "$dir/$name.old"
        echo "已更新到 $latest，原配置和密钥保持不变。"
    else
        mv -f "$dir/$name.old" "$dir/$name"
        systemctl restart "$service" && ready || fail '已还原旧程序，请检查服务状态。'
        fail "新版本启动失败，已回滚到 $current。"
    fi
}

uninstall_app() {
    local answer
    read -rp '卸载将停止服务并删除程序、配置和密钥，输入 y 确认：' answer
    [[ $answer == y || $answer == Y ]] || return 0
    if [[ -f $units/$timer ]]; then systemctl disable --now "$timer"; fi
    if [[ -f $units/$service ]]; then systemctl disable --now "$service"; fi
    rm -f "$units/$service" "$units/$timer" "$units/$updater"
    systemctl daemon-reload
    rm -f "$dir/$name"{,.new,.old} "$dir/version"{,.new} "$dir/config.yaml" "$dir/install.sh"
    if [[ -d $dir ]]; then rmdir --ignore-fail-on-non-empty "$dir"; fi
    echo '卸载完成。'
}

[[ $EUID == 0 ]] || fail '请使用 root 权限运行。'
[[ -d /run/systemd/system ]] || fail '需要使用 systemd 的 Linux 系统。'
action=${1:-}
if [[ -z $action ]]; then
    printf '1. 安装\n2. 更新\n3. 卸载\n'
    read -rp '请选择操作：' action
fi
exec 9>"/run/$name.lock"
flock -n 9 || fail '另一项安装或更新任务正在执行。'
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
case $action in
    1|install)
        for tool in python3 ss curl sha256sum; do command -v "$tool" >/dev/null || fail "请先安装 $tool"; done
        install_app ;;
    2|update) update_app ;;
    3|uninstall) uninstall_app ;;
    *) fail '请选择 1、2 或 3。' ;;
esac
