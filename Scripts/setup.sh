#!/usr/bin/env bash
# 注入器：将本仓库的默认设置、MAC 原厂化、LuCI NSS 概览补丁打入 ImmortalWrt 源码树
# 用法: ./Scripts/setup.sh <openwrt源码目录>
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="${1:?用法: setup.sh <openwrt源码目录>}"
QCOM="$SRC/target/linux/qualcommax"
BF="$QCOM/ipq60xx/base-files"
die() { echo "FATAL: $*" >&2; exit 1; }

# ---------- 基线自检 ----------
grep -q "define Device/link_nn6000-v2" "$QCOM/image/ipq60xx.mk" \
  || die "源码树缺少 Device/link_nn6000-v2 定义，检查 UPSTREAM_COMMIT"
grep -q "link_nn6000" "$SRC/package/firmware/ipq-wifi/Makefile" \
  || die "源码树缺少 ipq-wifi-link_nn6000 板卡数据包 (BDF)"
for p in luci-theme-maofan luci-app-maofan maofan-data maofan-stun; do
  [ -f "$SRC/package/maofan/$p/Makefile" ] || die "缺少 MaoFan 源码包: $p"
done
STATUS_JS="$SRC/feeds/luci/modules/luci-mod-status/htdocs/luci-static/resources/view/status/include/10_system.js"
[ -f "$STATUS_JS" ] || die "找不到 LuCI 状态概览脚本: $STATUS_JS"

# 幂等保护
[ ! -e "$BF/etc/uci-defaults/99-link-nn6000-v2" ] || die "源码树似乎已注入过，请使用干净的上游克隆"

# ---------- [1/4] 网口 MAC 原厂化（02_network 的 MAC 分配 case）----------
echo "==> [1/4] 注入网口 MAC 原厂化"
NET="$BF/etc/board.d/02_network"
ANCHOR="alfa-network,ap120c-ax)"
FRAG="$REPO_ROOT/Device/patches/net.ins.mac.before"
awk -v a="$ANCHOR" -v f="$FRAG" '
  { stripped = $0; sub(/^[[:space:]]+/, "", stripped) }
  index(stripped, a) == 1 && !done {
    c++
    if (c == 2) {
      while ((getline line < f) > 0) print line
      close(f)
      done = 1
    }
  }
  { print }
' "$NET" > "$NET.tmp" && mv "$NET.tmp" "$NET"
grep -qF 'lan_mac=$(mmc_get_mac_binary 0:ART 6)' "$NET" \
  || die "MAC 注入失败：未找到注入片段"
awk '/ipq60xx_setup_macs/{macs=1} macs && /mmc_get_mac_binary 0:ART 6/{found=1} END{exit !found}' "$NET" \
  || die "MAC 注入位置错误：必须位于 ipq60xx_setup_macs 的 MAC 分配 case 内"

# ---------- [2/4] 复制默认设置、NSS 状态采集脚本与 ACL ----------
echo "==> [2/4] 复制默认设置与 NSS 状态采集脚本"
mkdir -p "$SRC/files"
cp -a "$REPO_ROOT/Files/." "$SRC/files/"
chmod +x \
  "$SRC/files/etc/uci-defaults/99-link-nn6000-v2" \
  "$SRC/files/etc/init.d/link-nn6000-v2-defaults" \
  "$SRC/files/usr/bin/link-nn6000-v2-apply" \
  "$SRC/files/usr/bin/nss_status" \
  "$SRC/files/usr/libexec/rpcd/nss_status"

# ---------- [3/4] LuCI 概览页显示 NSS 使用情况 ----------
echo "==> [3/4] 注入 LuCI 状态概览 NSS 使用情况"
python3 "$REPO_ROOT/Scripts/patch_luci_nss.py" "$STATUS_JS"

# ---------- [4/4] NSS init 脚本 START= 上移（启动项页面可见）----------
echo "==> [4/4] 修正 NSS 启动脚本在 LuCI 启动项页面的显示"
NSS_INITS=(
  "$SRC/package/qca-nss/qca-nss-ecm/files/qca-nss-ecm.init"
  "$SRC/package/qca-nss/qca-nss-clients/files/qca-nss-netlink.init"
  "$SRC/package/kernel/mac80211/files/qca-nss-pbuf.init"
)
lift_start() {
  local file="$1" start n before after
  [ -f "$file" ] || { echo "  跳过（不存在）: $(basename "$file")"; return 0; }
  start="$(grep -m1 '^START=' "$file")" || return 0
  n="$(grep -n -m1 '^START=' "$file" | cut -d: -f1)"
  [ "$(head -n 1 "$file")" = "#!/bin/sh /etc/rc.common" ] || return 0
  [ "$n" -gt 2 ] || { echo "  无需上移: $(basename "$file")"; return 0; }
  before="$(grep -v '^START=' "$file" | cksum)"
  awk -v s="$start" -v n="$n" 'NR == 1 { print; print s; next } NR == n { next } { print }' \
    "$file" > "$file.tmp" && cat "$file.tmp" > "$file" && rm -f "$file.tmp"
  after="$(grep -v '^START=' "$file" | cksum)"
  [ "$before" = "$after" ] || die "START 上移改动了其余内容: $file"
  echo "  START 上移: $(basename "$file") (第 $n 行 -> 第 2 行)"
}
for f in "${NSS_INITS[@]}"; do lift_start "$f"; done

# ---------- 总自检 ----------
echo "==> 注入自检"
grep -qF '/luci-static/maofan' "$SRC/files/usr/bin/link-nn6000-v2-apply" \
  || die "缺少 MaoFan 默认主题设置"
grep -qF '10.0.0.1' "$SRC/files/usr/bin/link-nn6000-v2-apply" \
  || die "缺少管理地址 10.0.0.1 设置"
grep -qF 'password007' "$SRC/files/usr/bin/link-nn6000-v2-apply" \
  || die "缺少 Wi-Fi 密码设置"
grep -qF 'callNssStatus' "$STATUS_JS" \
  || die "LuCI NSS 概览补丁未生效"
[ -x "$SRC/files/usr/libexec/rpcd/nss_status" ] \
  || die "rpcd NSS 状态脚本不可执行"
echo "==> 全部注入项校验通过"
