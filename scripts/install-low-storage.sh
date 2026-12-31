#!/bin/sh
# Open-Box v0.1.526 slim 3_6_0-v6 专用安装(适用于 /overlay 约 40MB、/tmp tmpfs 180MB+、内存约 117MB 的 OpenWrt/LibWrt)
# 思路:3_6_0-v6 专用精简包(仅 sing-box 单内核,移除检测/自动更新与内核切换,32.2MB)持久保存在 /overlay;
#      运行目录放 /tmp(tmpfs,解压 76.4MB);配置目录软链回 /overlay;开机由 /etc/init.d/openbox-ramrestore 从本地包离线恢复(无需联网)。
# 用法: sh install-low-storage.sh [--restore]
set -eu

REPO="${OPENBOX_REPO:-tools-lfre/Open-Box}"
TAG="${OPENBOX_INSTALL_VERSION:-v0.1.526}"
MIRROR="${OPENBOX_MIRROR_PREFIX:-https://gh-proxy.com}"
PKG="open-box-${TAG}-linux-arm64-slim-360v6.tar.gz"
PERSIST_DIR="/overlay/open-box-low"
RUN_DIR="/tmp/open-box"
RESTORE_ONLY=0
[ "${1:-}" = "--restore" ] && RESTORE_ONLY=1

log() { echo "[open-box-low] $*"; }
fail() {
  # curl | sh 时脚本提前退出会让 curl 写管道收到 SIGPIPE,看起来多报一行
  # "curl: (23) Failure writing output to destination";把 stdin 剩余内容读掉再退出
  # 可让报错干净(终端交互运行时不读,避免卡住)。
  [ -t 0 ] || cat >/dev/null 2>&1 || true
  echo "[open-box-low] 错误: $*" >&2
  exit 1
}

if [ "$TAG" != "v0.1.526" ]; then
  fail "精简包目前仅提供 v0.1.526,当前指定:$TAG"
fi

# 空间与内存预检:精简包 32.3MB 存 /overlay,解压 76.4MB 到 /tmp(tmpfs) 会占用 RAM
_tmp_kb=$(df -Pk /tmp 2>/dev/null | awk 'END{print $4}')
_ov_kb=$(df -Pk /overlay 2>/dev/null | awk 'END{print $4}')
_mem_kb=$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo 2>/dev/null | head -n 1)
case "$_tmp_kb" in ''|*[!0-9]*) _tmp_kb=0 ;; esac
case "$_ov_kb" in ''|*[!0-9]*) _ov_kb=0 ;; esac
case "$_mem_kb" in ''|*[!0-9]*) _mem_kb=0 ;; esac
# 上次卸载残留的离线包(旧版网页卸载只删 /opt/open-box,把离线包留在 /overlay/open-box-low)
# 会让 /overlay 不足 36MB 而预检失败:重装前自动删掉旧离线包与校验文件(保留 data/)再重算空间。
if [ "$_ov_kb" -lt 36000 ] && [ -d "$PERSIST_DIR" ]; then
  _old=0
  for _f in "$PERSIST_DIR"/open-box-*.tar.gz; do
    [ -f "$_f" ] || continue
    rm -f "$_f" "$_f.sha256" 2>/dev/null || true
    _old=1
  done
  if [ "$_old" = "1" ]; then
    _ov_kb=$(df -Pk /overlay 2>/dev/null | awk 'END{print $4}')
    case "$_ov_kb" in ''|*[!0-9]*) _ov_kb=0 ;; esac
    log "检测到上次卸载残留的离线包,已清理旧离线包与校验文件(保留 data/),/overlay 现有约 $(($_ov_kb / 1024))MB 可用"
  fi
fi
[ "$_tmp_kb" -ge 90000 ] || fail "/tmp 可用约 $(($_tmp_kb / 1024))MB,v0.1.526 slim 解压需约 76.4MB(建议 90MB+)。"
[ "$_ov_kb" -ge 36000 ] || fail "/overlay 可用约 $(($_ov_kb / 1024))MB,精简包 32.3MB + 持久化配置需至少 36MB。可先执行专用卸载清理残留:curl -fsSL https://raw.githubusercontent.com/$REPO/main/scripts/uninstall-low-storage.sh | sh"
_min_mem="${OPENBOX_LOW_MIN_MEM:-95000}"
[ "$_mem_kb" -ge "$_min_mem" ] || fail "可用内存约 $(($_mem_kb / 1024))MB(当前 ${_mem_kb}KB):/tmp 是内存盘,写入 76.4MB 会直接消耗 RAM,需至少 $(($_min_mem / 1024))MB 可用内存。可先停用 homeproxy 等非必要服务或重启路由释放内存(查看:free -m);仍要强行继续可用 OPENBOX_LOW_MIN_MEM=78000 覆盖阈值(需小于当前可用 ${_mem_kb}KB;内存不足可能导致面板被 OOM 杀掉)。"

# 小脚本优先直连 raw.githubusercontent.com(gh-proxy 可能缓存旧版本)
fetch() {
  _url="$1"; _out="$2"
  if curl -fsSL --retry 2 --connect-timeout 15 -o "$_out" "$_url" 2>/dev/null; then
    return 0
  fi
  if [ -n "$MIRROR" ] && curl -fsSL --retry 2 --connect-timeout 15 -o "$_out" "$MIRROR/$_url" 2>/dev/null; then
    return 0
  fi
  curl -fsSL --retry 2 --connect-timeout 15 -o "$_out" "$_url"
}

BASEURL="https://github.com/$REPO/releases/download/$TAG"
mkdir -p "$PERSIST_DIR" "$RUN_DIR" "$PERSIST_DIR/data"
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

if [ "$RESTORE_ONLY" = "0" ]; then
  log "下载 3_6_0-v6 专用精简包 $PKG (约 32.2MB,单内核,无检测/自动更新与内核切换)..."
  fetch "$BASEURL/$PKG" "$PERSIST_DIR/$PKG" || fail "下载失败,请检查镜像或网络"
  log "下载校验文件..."
  fetch "$BASEURL/$PKG.sha256" "$PERSIST_DIR/$PKG.sha256" || fail "下载校验文件失败"
  ( cd "$PERSIST_DIR" && sha256sum -c "$PKG.sha256" ) || fail "SHA256 校验失败,已中止"
  # 清理旧版 slim 包,避免 /overlay 双份占用约 32MB
  rm -f "$PERSIST_DIR/open-box-${TAG}-linux-arm64-slim.tar.gz" \
        "$PERSIST_DIR/open-box-${TAG}-linux-arm64-slim.tar.gz.sha256"

  log "获取自有镜像的补丁版安装脚本..."
  if ! fetch "https://raw.githubusercontent.com/$REPO/main/scripts/install.sh" /tmp/open-box-install.sh; then
    log "raw 获取失败,回退从自有 Release 资产获取 install.sh..."
    fetch "$BASEURL/install.sh" /tmp/open-box-install.sh || fail "获取安装脚本失败(raw 与自有 Release 资产均不可达)"
  fi
  sh -n /tmp/open-box-install.sh || fail "安装脚本语法异常"
  grep -q 'OPENBOX_INSTALL_VERSION="${OPENBOX_INSTALL_VERSION:-v0.1.526}"' /tmp/open-box-install.sh \
    || fail "安装脚本版本锁定不是 v0.1.526(可能命中 CDN 旧缓存),请直连 raw.githubusercontent.com 重试"

  log "开始离线包安装(运行目录在 /tmp,不占用 /overlay)..."
  OPENBOX_TMPDIR=/tmp OPENBOX_HW_WARN_WAIT=0 \
    sh /tmp/open-box-install.sh --file "$PERSIST_DIR/$PKG"
fi

log "配置开机自动恢复..."
cat > /etc/init.d/openbox-ramrestore <<'EOF'
#!/bin/sh /etc/rc.common
# 开机把持久保存在 /overlay 的 Open-Box v0.1.526 slim 3_6_0-v6 专用包恢复到 /tmp(tmpfs)
START=90
STOP=10
start() {
  mkdir -p /tmp/open-box /overlay/open-box-low/data
  [ -e /tmp/open-box/data ] || ln -s /overlay/open-box-low/data /tmp/open-box/data
  _pkg=/overlay/open-box-low/open-box-v0.1.526-linux-arm64-slim-360v6.tar.gz
  # 兼容此前已安装旧 slim 包的设备
  [ -f "$_pkg" ] || _pkg=/overlay/open-box-low/open-box-v0.1.526-linux-arm64-slim.tar.gz
  [ -f "$_pkg" ] || return 0
  tar -xzf "$_pkg" -C /tmp/open-box
  for _f in update.sh uninstall.sh openwrt/bin/open-box debian/bin/open-box \
            openwrt/luci/htdocs/luci-static/resources/view/openbox/main.js \
            debian/systemd/openbox.service debian/systemd/openbox-panel.service; do
    [ -f "/tmp/open-box/$_f" ] && sed -i 's|liandu2024/Open-Box|tools-lfre/Open-Box|g' "/tmp/open-box/$_f" 2>/dev/null || true
  done
}
EOF
chmod +x /etc/init.d/openbox-ramrestore
/etc/init.d/openbox-ramrestore enable
if [ "$RESTORE_ONLY" = "1" ]; then
  /etc/init.d/openbox-ramrestore start || fail "从本地包恢复失败"
fi

if [ "$RESTORE_ONLY" = "0" ]; then
  log "完成。面板地址: http://<路由器IP>:3036"
  log "注意:运行目录在内存盘,重启后由 openbox-ramrestore 从 /overlay 本地包自动恢复;配置保存在 $PERSIST_DIR/data。请勿使用面板一键升级(会下载完整包导致空间不足)。"
  log "一键卸载(含离线包与开机恢复): curl -fsSL https://raw.githubusercontent.com/$REPO/main/scripts/uninstall-low-storage.sh | sh"
fi
