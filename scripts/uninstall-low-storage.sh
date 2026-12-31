#!/bin/sh
# Open-Box 3_6_0-v6 低存储专用一键卸载脚本(POSIX sh,兼容 OpenWrt ash)。
# 相比官方 uninstall.sh,额外彻底清理 install-low-storage.sh 创建的残留:
#   - /etc/init.d/openbox-ramrestore(开机从本地包离线恢复的服务)
#   - /overlay/open-box-low(32.2MB 离线包、.sha256、持久化 data/)
#   - /opt/open-box -> /tmp/open-box 软链与 /tmp/open-box 内存盘运行目录
# 用法:
#   curl -fsSL https://raw.githubusercontent.com/tools-lfre/Open-Box/main/scripts/uninstall-low-storage.sh | sh
#   sh uninstall-low-storage.sh            # 完全卸载(含离线包与 data/)
#   sh uninstall-low-storage.sh --keep-data # 保留 /overlay/open-box-low/data 配置
set -eu
trap '' PIPE

REPO="${OPENBOX_REPO:-tools-lfre/Open-Box}"
TAG="${OPENBOX_INSTALL_VERSION:-v0.1.526}"
PERSIST_DIR="/overlay/open-box-low"
RUN_DIR="/tmp/open-box"
OPT_LINK="/opt/open-box"
RESTORE_INIT="/etc/init.d/openbox-ramrestore"
KEEP_DATA=0
OFFICIAL_TMP=""

log() { echo "[open-box-low] $*"; }
warn() { echo "[open-box-low] 警告:$*" >&2; }
fail() { echo "[open-box-low] 错误:$*" >&2; drain_stdin; exit 1; }

# curl | sh 时把管道里剩余内容排空,避免退出后 curl 报 (23) 被误当成下载失败
drain_stdin() {
  [ -t 0 ] && return 0
  if command -v timeout >/dev/null 2>&1; then
    timeout 3 cat >/dev/null 2>&1 || true
  fi
  return 0
}
trap 'rm -f -- "${OFFICIAL_TMP:-}" 2>/dev/null || true' EXIT INT TERM

usage() {
  cat <<'EOF'
用法: sh uninstall-low-storage.sh [--keep-data]

  --keep-data  保留 /overlay/open-box-low/data(数据库、订阅、规则集等),仅删除离线包与程序
  默认         完全卸载:同时删除离线包、开机恢复服务、运行目录与 data/
  -h, --help   显示本帮助

  curl | sh 一键完全卸载:
  curl -fsSL https://raw.githubusercontent.com/tools-lfre/Open-Box/main/scripts/uninstall-low-storage.sh | sh
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --keep-data) KEEP_DATA=1 ;;
    -h|--help) usage; drain_stdin; exit 0 ;;
    *) fail "未知参数:$1(可用 --keep-data;--help 查看用法)" ;;
  esac
  shift
done

[ "$(id -u)" = "0" ] || fail "请以 root 身份运行本脚本。"

# ---------- 1) 先停用开机离线恢复,防止清理过程中或下次重启又被解回 /tmp/open-box ----------
if [ -e "$RESTORE_INIT" ]; then
  log "停用开机离线恢复 $RESTORE_INIT ..."
  if [ -x "$RESTORE_INIT" ]; then
    "$RESTORE_INIT" stop >/dev/null 2>&1 || true
    "$RESTORE_INIT" disable >/dev/null 2>&1 || true
  fi
fi

# 内置精简系统清理:仅用于本地与自有 Release 都拿不到官方 uninstall.sh 的断网场景
fallback_system_cleanup() {
  for _svc in /etc/init.d/openbox-panel /etc/init.d/openbox; do
    if [ -x "$_svc" ]; then
      "$_svc" stop >/dev/null 2>&1 || true
      "$_svc" disable >/dev/null 2>&1 || true
    fi
  done
  if command -v nft >/dev/null 2>&1; then
    nft delete table inet openbox >/dev/null 2>&1 || true
    nft delete table inet openbox_dns_transition >/dev/null 2>&1 || true
  fi
  if command -v uci >/dev/null 2>&1; then
    uci -q delete firewall.openbox_panel || true
    uci -q delete firewall.openbox_dns || true
    uci -q delete firewall.openbox_tun_forward || true
    uci -q delete firewall.openbox_tun_docker_forward || true
    uci -q delete firewall.openbox_tun_input || true
    uci -q delete firewall.openbox_v6block || true
    for _rule in $(uci -q show firewall 2>/dev/null | sed -n 's/^firewall\.\(openbox_srv_[A-Za-z0-9_]*\)=rule$/\1/p'); do
      uci -q delete "firewall.$_rule" || true
    done
    if [ -n "$(uci -q changes firewall)" ]; then
      uci -q commit firewall
      /etc/init.d/firewall reload >/dev/null 2>&1 || true
    fi
  fi
  rm -f /etc/init.d/openbox /etc/init.d/openbox-panel \
        /www/luci-static/resources/view/openbox/main.js \
        /www/luci-static/resources/view/openbox/status.js \
        /usr/share/luci/menu.d/luci-app-openbox.json \
        /usr/lib/lua/luci/controller/openbox_compat.lua \
        /usr/share/rpcd/acl.d/luci-app-openbox.json
  rmdir /www/luci-static/resources/view/openbox 2>/dev/null || true
  if [ -L /usr/bin/open-box ]; then rm -f /usr/bin/open-box; fi
  rm -rf /tmp/luci-*cache* 2>/dev/null || true
}

# ---------- 2) 优先复用随包自带的官方卸载脚本(完全离线),其次自有 Release 资产 ----------
_official=""
if [ -f "$OPT_LINK/uninstall.sh" ]; then
  _official="$OPT_LINK/uninstall.sh"
elif [ -f "$RUN_DIR/uninstall.sh" ]; then
  _official="$RUN_DIR/uninstall.sh"
else
  _dl="/tmp/.openbox-uninstall-official.$$.sh"
  if curl -fsSL --connect-timeout 8 --max-time 20 -o "$_dl" \
      "https://github.com/$REPO/releases/download/$TAG/uninstall.sh" 2>/dev/null && [ -s "$_dl" ]; then
    _official="$_dl"
    OFFICIAL_TMP="$_dl"
  fi
fi

if [ -n "$_official" ]; then
  log "调用官方卸载脚本清理服务、防火墙与 LuCI..."
  # OPENBOX_UNINSTALL_NO_PROMPT=1 保证 --keep-data 时不被交互提问改写成 --purge
  if [ "$KEEP_DATA" -eq 0 ]; then
    OPENBOX_UNINSTALL_NO_PROMPT=1 sh "$_official" --purge </dev/null \
      || warn "官方卸载脚本返回异常,继续执行低存储残留清理"
  else
    OPENBOX_UNINSTALL_NO_PROMPT=1 sh "$_official" </dev/null \
      || warn "官方卸载脚本返回异常,继续执行低存储残留清理"
  fi
  if [ -n "$OFFICIAL_TMP" ]; then
    rm -f -- "$OFFICIAL_TMP" 2>/dev/null || true
    OFFICIAL_TMP=""
  fi
else
  log "未找到官方卸载脚本且网络不可用,执行内置精简系统清理..."
  fallback_system_cleanup
fi

# ---------- 3) 清理低存储 fork 专属残留(幂等,可重复执行) ----------
log "删除 $RESTORE_INIT ..."
if [ -x "$RESTORE_INIT" ]; then
  "$RESTORE_INIT" stop >/dev/null 2>&1 || true
  "$RESTORE_INIT" disable >/dev/null 2>&1 || true
fi
rm -f "$RESTORE_INIT" /etc/rc.d/?*openbox-ramrestore 2>/dev/null || true

# 先摘软链,绝不随 /tmp/open-box/data -> $PERSIST_DIR/data 跟随删除持久化配置
if [ -L "$OPT_LINK" ]; then rm -f -- "$OPT_LINK"; fi
if [ -L "$RUN_DIR/data" ]; then rm -f -- "$RUN_DIR/data"; fi
if [ -L "$RUN_DIR" ]; then
  rm -f -- "$RUN_DIR"
elif [ -d "$RUN_DIR" ]; then
  rm -rf -- "$RUN_DIR"
fi

if [ -e "$PERSIST_DIR" ]; then
  if [ "$KEEP_DATA" -eq 0 ]; then
    log "删除离线包与持久化目录 $PERSIST_DIR ..."
    rm -rf -- "$PERSIST_DIR"
  else
    log "删除 $PERSIST_DIR 中的离线包与校验文件(保留 data/)..."
    for _entry in "$PERSIST_DIR"/*; do
      [ -e "$_entry" ] || continue
      [ "$(basename -- "$_entry")" = "data" ] && continue
      rm -rf -- "$_entry"
    done
    for _entry in "$PERSIST_DIR"/.open-box-*; do
      [ -e "$_entry" ] || continue
      rm -rf -- "$_entry"
    done
  fi
fi

# 清理安装/卸载过程可能留下的临时文件与目录
rm -f /tmp/open-box-install.sh /tmp/openbox-uninstall.status /tmp/openbox-uninstall.log 2>/dev/null || true
for _tmp in /tmp/.open-box-old.* /tmp/.openbox-uninstall.*.sh \
            /opt/.open-box-install.* /opt/.open-box-update.* \
            /overlay/.open-box-install.* /overlay/.open-box-update.*; do
  if [ -e "$_tmp" ]; then rm -rf -- "$_tmp"; fi
done

echo ""
if [ "$KEEP_DATA" -eq 1 ]; then
  log "3_6_0-v6 低存储版已卸载,配置保留在 $PERSIST_DIR/data。"
else
  log "3_6_0-v6 低存储版已完全卸载(离线包、开机恢复服务、运行目录与 data/ 均已清除)。"
fi
if [ -d /overlay ]; then
  log "当前 /overlay 空间: $(df -h /overlay 2>/dev/null | awk 'END{printf "%s 可用 (%s 已用)", $4, $5}')"
fi
drain_stdin
