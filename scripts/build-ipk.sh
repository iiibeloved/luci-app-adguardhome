#!/bin/sh
# Build an arch=all ipk without the OpenWrt SDK (OpenWrt-compatible ar/tar format).
# Same approach as luci-app-menusort so firmware repos can consume it identically.
set -eu
VER="${VERSION:-1.0.3}"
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

# The package does NOT ship /etc/config/adguardhome (only .default), because
# opkg overwrites it on upgrade. But opkg also REMOVES files owned by the old
# version that are absent from the new one -- so a plain upgrade from
# v1.0.0/1.0.1/1.0.2 silently deletes the live UCI file. preinst runs before
# that removal: stash the live config, then postinst puts it back.
# (conffiles proved unreliable on iStoreOS opkg: --force-reinstall still
# overwrote the file even when it was declared as a conffile.)
cat > "$WORK/control/preinst" <<'PREINST'
#!/bin/sh
# Runs before opkg removes files owned by the previous version.
if [ -f /etc/config/adguardhome ]; then
    cp -a /etc/config/adguardhome /tmp/adguardhome.uci.upgrade
fi
exit 0
PREINST
chmod 755 "$WORK/control/preinst"

cat > "$WORK/control/postinst" <<'PINST'
#!/bin/sh
UCI=/etc/config/adguardhome
BAK=/tmp/adguardhome.uci.upgrade
if [ ! -f "$UCI" ] && [ -f "$BAK" ]; then
    # opkg removed the old file: put the user's real config back.
    cp -a "$BAK" "$UCI"
elif [ ! -f "$UCI" ]; then
    # Fresh install: seed defaults only once.
    cp /etc/config/adguardhome.default "$UCI"
fi
rm -f "$BAK"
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
