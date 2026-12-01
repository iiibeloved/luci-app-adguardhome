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

# Declare the UCI config as a conffile. Without this, opkg overwrites
# /etc/config/adguardhome on upgrade, silently dropping the user's config
# path, admin password and custom DNS port.
printf '/etc/config/adguardhome\n' > "$WORK/control/conffiles"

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
