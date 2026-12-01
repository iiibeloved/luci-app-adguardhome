#!/bin/sh
# Build an arch=all ipk without the OpenWrt SDK (OpenWrt-compatible ar/tar format).
# Same approach as luci-app-menusort so firmware repos can consume it identically.
set -eu
VER="${VERSION:-1.0.2}"
REL="${RELEASE:-1}"
OUT="${OUTDIR:-dist}"
PKG=luci-app-adguardhome
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
ROOT_DIR=$(cd "$SCRIPT_DIR/.." && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$WORK/control" "$WORK/data" "$ROOT_DIR/$OUT"
cp -a "$ROOT_DIR/root/." "$WORK/data/"

chmod -R a+rX "$WORK/data"
chmod 755 "$WORK/data/usr/libexec/istorec/adguardhome.sh"
chmod 755 "$WORK/data/etc/uci-defaults/99-adguardhome"

SIZE=$(du -sk "$WORK/data" | awk '{print $1}')
cat > "$WORK/control/control" <<CTRL
Package: $PKG
Version: $VER-$REL
Depends: luci-base, luci-lib-taskd, docker, lsblk
Source: https://github.com/iiibeloved/$PKG
SourceName: $PKG
Section: luci
SourceDateEpoch: $(date +%s)
Architecture: all
Installed-Size: $SIZE
Description: LuCI AdGuard Home manager (install-on-page Docker deploy)
CTRL

# The package does NOT ship /etc/config/adguardhome (only .default).
# postinst creates it once, and leaves any existing user config untouched.
# conffiles proved unreliable on iStoreOS opkg: --force-reinstall still
# overwrote the file even when it was declared as a conffile.
cat > "$WORK/control/postinst" <<'PINST'
#!/bin/sh
[ -f /etc/config/adguardhome ] || cp /etc/config/adguardhome.default /etc/config/adguardhome
exit 0
PINST
chmod 755 "$WORK/control/postinst"

echo "2.0" > "$WORK/debian-binary"

( cd "$WORK/data" && tar --format=gnu --owner=0 --group=0 --numeric-owner --sort=name -cf - . | gzip -n - > "$WORK/data.tar.gz" )
( cd "$WORK/control" && tar --format=gnu --owner=0 --group=0 --numeric-owner --sort=name -cf - . | gzip -n - > "$WORK/control.tar.gz" )

IPK="$ROOT_DIR/$OUT/${PKG}_${VER}-${REL}_all.ipk"
( cd "$WORK" && tar --format=gnu --owner=0 --group=0 --numeric-owner --sort=name -cf - \
      ./debian-binary ./data.tar.gz ./control.tar.gz | gzip -n - > "$IPK" )

( cd "$ROOT_DIR/$OUT" && sha256sum "${PKG}_${VER}-${REL}_all.ipk" > "${PKG}_${VER}-${REL}_all.ipk.sha256" )
echo "== 产物 =="
ls -l "$ROOT_DIR/$OUT"
cat "$ROOT_DIR/$OUT/${PKG}_${VER}-${REL}_all.ipk.sha256"
