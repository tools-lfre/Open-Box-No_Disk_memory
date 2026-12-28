#!/bin/sh
# Open-Box v0.1.301 低存储设备一键安装(适用于 /overlay ~40MB、/tmp tmpfs 180MB+ 的 OpenWrt/LibWrt)
# 思路:完整包 71.8MB 不落盘,流式解压到 /tmp/open-box(解压后 166.7MB);
#      配置目录软链到 /overlay/open-box-low/data 持久化;开机由 openbox-ramrestore 从自有仓库流式恢复。
# 用法: sh install-low-storage.sh [--restore]
set -eu

REPO="${OPENBOX_REPO:-tools-lfre/Open-Box-No_Disk_memory}"
TAG="${OPENBOX_INSTALL_VERSION:-v0.1.301}"
MIRROR="${OPENBOX_MIRROR_PREFIX:-https://gh-proxy.com}"
PKG="open-box-${TAG}-linux-arm64.tar.gz"
BASEURL="https://github.com/$REPO/releases/download/$TAG"
PERSIST_DIR="/overlay/open-box-low"
RUN_DIR="/tmp/open-box"
RESTORE_ONLY=0
[ "${1:-}" = "--restore" ] && RESTORE_ONLY=1

log() { echo "[open-box-low] $*"; }
fail() { echo "[open-box-low] 错误: $*" >&2; exit 1; }

# 空间与内存预检:v0.1.301 arm64 解压 166.7MB(含 93.8MB Node 运行时),放 /tmp(tmpfs) 直接吃 RAM
_tmp_kb=$(df -Pk /tmp 2>/dev/null | awk 'END{print $4}')
_ov_kb=$(df -Pk /overlay 2>/dev/null | awk 'END{print $4}')
_mem_kb=$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo 2>/dev/null | head -n 1)
case "$_tmp_kb" in ''|*[!0-9]*) _tmp_kb=0 ;; esac
case "$_ov_kb" in ''|*[!0-9]*) _ov_kb=0 ;; esac
case "$_mem_kb" in ''|*[!0-9]*) _mem_kb=0 ;; esac
[ "$_tmp_kb" -ge 175000 ] || fail "/tmp 可用约 $(($_tmp_kb / 1024))MB,v0.1.301 流式解压需约 170MB,空间不足。"
[ "$_ov_kb" -ge 6000 ] || fail "/overlay 可用约 $(($_ov_kb / 1024))MB,持久配置需至少 6MB。"
_min_mem="${OPENBOX_LOW_MIN_MEM:-140000}"
[ "$_mem_kb" -ge "$_min_mem" ] || fail "可用内存约 $(($_mem_kb / 1024))MB:/tmp 是内存盘,写入 166.7MB 会直接消耗 RAM,需至少 $(($_min_mem / 1024))MB 可用内存。v0.1.301(Node 版)在本机内存不足,无法运行;可改用 v0.1.526 slim 版(Go 面板,解压约 76MB),或为设备增加内存/swap。"

fetch() {
  _url="$1"; _out="$2"
  if [ -n "$MIRROR" ] && curl -fsSL --retry 2 --connect-timeout 15 -o "$_out" "$MIRROR/$_url" 2>/dev/null; then
    return 0
  fi
  curl -fsSL --retry 2 --connect-timeout 15 -o "$_out" "$_url"
}

# 流式下载禁止 --retry:重试会把整份tar.gz再次拼进管道,导致tar报错且SHA256必然不匹配
stream_url() {
  _url="$1"
  if [ -n "$MIRROR" ] && curl -fsSL --connect-timeout 15 "$MIRROR/$_url"; then
    return 0
  fi
  curl -fsSL --connect-timeout 15 "$_url"
}

mkdir -p "$PERSIST_DIR/data" "$RUN_DIR"
[ -e "$RUN_DIR/data" ] || ln -s "$PERSIST_DIR/data" "$RUN_DIR/data"
if [ -L /opt/open-box ]; then
  :
elif [ -d /opt/open-box ]; then
  if ! rmdir /opt/open-box 2>/dev/null; then
    log "检测到 /opt/open-box 非空(应为之前失败安装残留),移至 /tmp/.open-box-old.$$"
    mv /opt/open-box "/tmp/.open-box-old.$$" 2>/dev/null || fail "/opt/open-box 非空且无法移走,请手动检查残留"
  fi
fi
[ -e /opt/open-box ] || ln -s "$RUN_DIR" /opt/open-box

log "流式下载并解压 $PKG (压缩 71.8MB / 解压 166.7MB,不落盘)..."
_fifo="/tmp/.ob-stream.$$"
_actual="/tmp/.ob-actual.$$"
_shafile="/tmp/.ob-sha.$$"
fetch "$BASEURL/$PKG.sha256" "$_shafile" || fail "下载校验文件失败"
_expect=$(awk 'NR==1{print $1}' "$_shafile" | tr -d '\r')
case "$_expect" in ''|*[!0-9a-fA-F]*) fail "校验文件格式异常" ;; esac
if mkfifo "$_fifo" 2>/dev/null; then
  sha256sum "$_fifo" > "$_actual" & _hpid=$!
  stream_url "$BASEURL/$PKG" | tee "$_fifo" | tar -xzf - -C "$RUN_DIR"
  _rc=$?
  wait "$_hpid" 2>/dev/null || true
  rm -f "$_fifo"
  [ "$_rc" = 0 ] || fail "下载或解压失败(rc=$_rc)"
  _got=$(awk 'NR==1{print $1}' "$_actual" 2>/dev/null)
  [ "$_got" = "$_expect" ] || fail "SHA256 不匹配(期望 $_expect,实际 $_got)"
else
  log "警告:mkfifo 不可用,跳过整包 SHA256 校验,改用版本与关键文件校验"
  stream_url "$BASEURL/$PKG" | tar -xzf - -C "$RUN_DIR" || fail "下载或解压失败"
fi
rm -f "$_actual" "$_shafile"

chmod +x "$RUN_DIR/node/bin/node" "$RUN_DIR/bin/sing-box" "$RUN_DIR/openwrt/bin/open-box" 2>/dev/null || true
_got_ver=$(sed -n 's/.*"version" *: *"\([^"]*\)".*/\1/p' "$RUN_DIR/meta.json" 2>/dev/null | head -n 1)
[ "$_got_ver" = "$TAG" ] || fail "解压后版本 $_got_ver 与锁定版本 $TAG 不符"
[ -x "$RUN_DIR/node/bin/node" ] && [ -x "$RUN_DIR/bin/sing-box" ] || fail "关键运行时缺失"

log "修正本机部署脚本的仓库地址 -> $REPO"
for _f in update.sh uninstall.sh openwrt/bin/open-box \
          openwrt/luci/htdocs/luci-static/resources/view/openbox/main.js \
          debian/systemd/openbox.service debian/systemd/openbox-panel.service; do
  [ -f "$RUN_DIR/$_f" ] && sed -i "s|liandu2024/Open-Box|$REPO|g" "$RUN_DIR/$_f" 2>/dev/null || true
done

log "铺装 OpenWrt 服务与 LuCI 文件..."
cp "$RUN_DIR/openwrt/initd/openbox" /etc/init.d/openbox || fail "无法安装 /etc/init.d/openbox"
cp "$RUN_DIR/openwrt/initd/openbox-panel" /etc/init.d/openbox-panel || fail "无法安装 /etc/init.d/openbox-panel"
chmod +x /etc/init.d/openbox /etc/init.d/openbox-panel
ln -sf "$RUN_DIR/openwrt/bin/open-box" /usr/bin/open-box 2>/dev/null || true
mkdir -p /www/luci-static/resources/view/openbox /usr/share/luci/menu.d /usr/share/rpcd/acl.d
cp "$RUN_DIR"/openwrt/luci/htdocs/luci-static/resources/view/openbox/*.js /www/luci-static/resources/view/openbox/ || true
cp "$RUN_DIR/openwrt/luci/root/usr/share/luci/menu.d/luci-app-openbox.json" /usr/share/luci/menu.d/ || true
cp "$RUN_DIR/openwrt/luci/root/usr/share/rpcd/acl.d/luci-app-openbox.json" /usr/share/rpcd/acl.d/ || true
rm -rf /tmp/luci-*cache* 2>/dev/null || true
/etc/init.d/rpcd restart >/dev/null 2>&1 || true

if [ "$RESTORE_ONLY" = "0" ]; then
  fetch "https://raw.githubusercontent.com/$REPO/main/scripts/install-low-storage.sh" "$PERSIST_DIR/install-low-storage.sh" || fail "无法保存开机恢复脚本"
  cat > /etc/init.d/openbox-ramrestore <<EOF
#!/bin/sh /etc/rc.common
# 开机从自有仓库流式恢复 Open-Box 到 /tmp(tmpfs)
START=90
STOP=10
start() {
  [ -f "$PERSIST_DIR/install-low-storage.sh" ] || return 0
  sh "$PERSIST_DIR/install-low-storage.sh" --restore
}
EOF
  chmod +x /etc/init.d/openbox-ramrestore
  /etc/init.d/openbox-ramrestore enable
  log "已配置开机自动恢复(START=90)..."
  /etc/init.d/openbox-panel enable || true
  /etc/init.d/openbox-panel start || true
  log "完成。面板地址: http://<路由器IP>:3036"
  log "注意:运行目录在内存盘,开机需联网从 $REPO 恢复;配置保存在 $PERSIST_DIR/data;请勿使用面板一键升级。"
fi
