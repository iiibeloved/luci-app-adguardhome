#!/bin/sh
# Self-test for the single-source-of-truth DNS port logic.
# Runs on any POSIX shell (dev machine or GitHub Actions), no router needed.
# It stubs uci/docker and exercises the real functions from adguardhome.sh.
set -u

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
SRC="$SCRIPT_DIR/../root/usr/libexec/istorec/adguardhome.sh"
WORK=$(mktemp -d)
FAIL=0

# Function definitions only - drop the top-level action dispatcher.
sed -n '/^CONTAINER=/,/^case "\$ACTION" in/p' "$SRC" | sed '$d' > "$WORK/lib.sh"
. "$WORK/lib.sh"

UCI_LOG="$WORK/uci.log"
U_DNS="5335"
U_PTR=""
U_WEB="3000"
U_DHCP="53"
U_NORESOLV=""

uci() {
    echo "$*" >> "$UCI_LOG"
    case "$*" in
        *"[0].dns_port"*)           printf '%s\n' "$U_DNS" ;;
        *"[0].ptr_upstream_port"*)  printf '%s\n' "$U_PTR" ;;
        *"[0].web_port"*)           printf '%s\n' "$U_WEB" ;;
        *"dhcp.@dnsmasq[0].port"*)  printf '%s\n' "$U_DHCP" ;;
        *"dhcp.@dnsmasq[0].noresolv"*) printf '%s\n' "$U_NORESOLV" ;;
        *) return 0 ;;
    esac
}
docker()  { return 0; }
curl()    { return 0; }
pgrep()   { return 1; }

check() {
    if [ "$2" = "$3" ]; then
        printf '  OK   %-42s %s\n' "$1" "$2"
    else
        printf '  FAIL %-42s got [%s], want [%s]\n' "$1" "$2" "$3"
        FAIL=1
    fi
}

echo "== 1. dns_port / ptr_port derivation =="
U_DNS="5335"; U_PTR=""; U_WEB="3000"; U_DHCP="53"
check "default dns_port"                 "$(get_dns_port)" "5335"
check "default PTR follows dnsmasq:53"   "$(get_ptr_port 5335)" "53"

U_DNS="5400"; U_PTR="dns"
check "custom dns_port"                  "$(get_dns_port)" "5400"
check "ptr=dns follows custom port"      "$(get_ptr_port 5400)" "5400"

U_PTR="5300"
check "explicit numeric PTR port"        "$(get_ptr_port 5400)" "5300"

U_PTR=""; U_DHCP="5353"
check "PTR auto follows moved dnsmasq"   "$(get_ptr_port 5400)" "5353"
U_DHCP="53"

U_DNS="53"
check "reject 53 (dnsmasq)"              "$(get_dns_port)" "5335"
U_DNS="5353"
check "reject 5353 (mDNS/avahi)"         "$(get_dns_port)" "5335"
U_DNS="abc"
check "reject non-numeric"               "$(get_dns_port)" "5335"
U_DNS="70000"
check "reject out-of-range"              "$(get_dns_port)" "5335"
U_DNS="3000"; U_WEB="3000"
check "avoid web_port collision"         "$(get_dns_port)" "5335"
U_DNS="5335"; U_WEB="3000"; U_PTR=""

echo "== 2. YAML sync (dns.port + local_ptr_upstreams) =="
YAML="$WORK/AdGuardHome.yaml"
cat > "$YAML" <<'YAML_EOF'
http:
  address: 0.0.0.0:3000
  port: 3000
dns:
  bind_hosts:
    - 0.0.0.0
  port: 53
  local_ptr_upstreams:
    - 127.0.0.1:5353
  upstream_dns:
    - https://doh.pub/dns-query
  edns_client_subnet:
    enabled: false
  cache_size: 4194304
  filters_update_interval: 24
tls:
  enabled: false
YAML_EOF

sync_yaml "$YAML" 5400 53 12 >/dev/null
check "dns.port -> 5400"                 "$(grep -c '^  port: 5400$' "$YAML")" "1"
check "http port 3000 untouched"         "$(grep -c '^  port: 3000$' "$YAML")" "1"
check "local_ptr_upstreams -> :53"       "$(grep -c '^    - 127.0.0.1:53$' "$YAML")" "1"
check "no stale :5353"                   "$(grep -c '127.0.0.1:5353' "$YAML")" "0"
check "cache_size patched"               "$(grep -c '^  cache_size: 104857600$' "$YAML")" "1"
check "filter interval -> 12"            "$(grep -c '^  filters_update_interval: 12$' "$YAML")" "1"
check "EDNS enabled"                     "$(grep -A1 '^  edns_client_subnet:' "$YAML" | grep -c 'enabled: true')" "1"

sync_yaml "$YAML" 5400 53 12 >/dev/null
check "idempotent (dns.port)"            "$(grep -c '^  port: 5400$' "$YAML")" "1"
check "idempotent (ptr)"                 "$(grep -c '^    - 127.0.0.1:53$' "$YAML")" "1"

sync_yaml "$YAML" 6100 6100 24 >/dev/null
check "re-sync to another dns_port"      "$(grep -c '^  port: 6100$' "$YAML")" "1"
check "re-sync to another ptr port"      "$(grep -c '^    - 127.0.0.1:6100$' "$YAML")" "1"

echo "== 3. dnsmasq upstream rebuild =="
U_DNS="5400"
prepare_dns 5400 >/dev/null
check "dnsmasq.port removed (stays 53)"  "$(grep -cF 'delete dhcp.@dnsmasq[0].port' "$UCI_LOG")" "1"
check "no hardcoded DHCP option 6"       "$(grep -cF 'delete dhcp.lan.dhcp_option' "$UCI_LOG")" "1"
check "AGH upstream = 127.0.0.1#5400"   "$(grep -cF 'server=127.0.0.1#5400' "$UCI_LOG")" "1"
check "fallback 223.5.5.5"               "$(grep -cF 'server=223.5.5.5' "$UCI_LOG")" "1"
check "fallback 119.29.29.29"            "$(grep -cF 'server=119.29.29.29' "$UCI_LOG")" "1"
check "noresolv=1"                       "$(grep -cF 'noresolv=1' "$UCI_LOG")" "1"
check "strictorder=1"                    "$(grep -cF 'strictorder=1' "$UCI_LOG")" "1"
check "no port=5353 set anywhere"        "$(grep -c 'port=5353' "$UCI_LOG")" "0"

echo "== 4. no hardcoded port leftovers in shipped files =="
SH="$SCRIPT_DIR/../root/usr/libexec/istorec/adguardhome.sh"
check "script has no '127.0.0.1:5353'"  "$(grep -cF '127.0.0.1:5353' "$SH")" "0"
check "script never moves dnsmasq off 53" "$(grep -cF 'uci set dhcp.@dnsmasq[0].port' "$SH")" "0"
if grep -qF '127.0.0.1:${ptrport}' "$SH"; then PTRVAR=1; else PTRVAR=0; fi
check "dns_config uses \$ptrport"       "$PTRVAR" "1"
check "yaml port uses \$dnsport"        "$(grep -cF 'sub(/[0-9]+/, dp)' "$SH")" "1"

echo "== 5. config preservation + config_path recovery =="
IPKSH="$SCRIPT_DIR/../scripts/build-ipk.sh"
DEF="$SCRIPT_DIR/../root/etc/config/adguardhome.default"
UCID="$SCRIPT_DIR/../root/etc/uci-defaults/99-adguardhome"
SHIPPED="$SCRIPT_DIR/../root/etc/config/adguardhome"
check "package ships no live UCI file"  "$(test ! -f "$SHIPPED" && echo 0 || echo 1)" "0"
check "default template dns_port=5335"  "$(grep -cF "option dns_port '5335'" "$DEF")" "1"
check "uci-defaults guarded creation"  "$(grep -cF 'adguardhome.default' "$UCID")" "1"
if grep -qF 'control/postinst' "$IPKSH"; then PI_OK=1; else PI_OK=0; fi
check "build-ipk creates postinst"     "$PI_OK" "1"
check "build-ipk creates preinst"      "$(grep -cF 'cat > "$WORK/control/preinst"' "$IPKSH")" "1"
check "preinst backs up live UCI"      "$(grep -cF 'cp -a /etc/config/adguardhome /tmp/adguardhome.uci.upgrade' "$IPKSH")" "1"
check "postinst restores the backup"   "$(grep -cF 'cp -a "$BAK" "$UCI"' "$IPKSH")" "1"
check "fresh install seeds defaults"   "$(grep -cF 'cp /etc/config/adguardhome.default "$UCI"' "$IPKSH")" "1"
check "postinst only writes if absent" "$(grep -cF '[ ! -f "$UCI" ]' "$IPKSH")" "2"
mkdir -p "$WORK/fakeconf/conf"
docker() {
    if [ "$1" = "inspect" ]; then echo "$WORK/fakeconf/conf"; else return 0; fi
}
check "config_path recovered from mount" "$(resolve_config_path)" "$WORK/fakeconf"
check "recovery written back to UCI"     "$(grep -cF "config_path=$WORK/fakeconf" "$UCI_LOG")" "1"

echo "== 6. UI hint + release version consistency =="
CFG="$SCRIPT_DIR/../root/usr/lib/lua/luci/model/cbi/adguardhome/config.lua"
MK="$SCRIPT_DIR/../Makefile"
WF="$SCRIPT_DIR/../.github/workflows/build.yml"
check "dns_port hint uses cbi description" "$(grep -cF 'o.description = translate("默认 5335；请勿使用 53' "$CFG")" "1"
check "hint also forbids 5353"            "$(grep -cF '5353（mDNS/avahi 保留）' "$CFG")" "1"
check "admin_pass hint style preserved"   "$(grep -cF 'o.description = translate("首次安装时写入' "$CFG")" "1"
check "Makefile version 1.0.3"            "$(grep -cF 'PKG_VERSION:=1.0.3' "$MK")" "1"
check "build-ipk.sh default 1.0.3"        "$(grep -cF 'VER="${VERSION:-1.0.3}"' "$IPKSH")" "1"
check "workflow dispatch default 1.0.3"   "$(grep -cF 'default: "1.0.3"' "$WF")" "1"
check "workflow uploads only built ipk"   "$(grep -cF 'path: dist/luci-app-adguardhome_${{ steps.ver.outputs.version }}-1_all.ipk*' "$WF")" "1"

echo "== 7. admin password can be changed on 升级/应用 =="
check "auth_ok credential probe"        "$(grep -cF 'auth_ok()' "$SH")" "1"
check "extract_users helper"            "$(grep -cF 'extract_users()' "$SH")" "1"
check "merge_users helper"              "$(grep -cF 'merge_users()' "$SH")" "1"
check "apply_credentials wizard call"   "$(grep -cF 'apply_credentials()' "$SH")" "1"
check "hide yaml to trigger first run"  "$(grep -cF 'mv "$cfgyaml" "$cred_fresh"' "$SH")" "1"
check "new hash merged into old yaml"   "$(grep -cF 'merge_users "$cfgyaml" "$new_users"' "$SH")" "1"
check "wizard called on every change"   "$(grep -cF 'cred_code=$(apply_credentials "$webport"' "$SH")" "1"
check "state file is primary signal"    "$(grep -cF 'elif cred_load && [ "$CRED_USER" = "$user" ]' "$SH")" "1"
check "state file saved on success"     "$(grep -cF 'cred_save "$user" "$pass"' "$SH")" "3"
check "failure rolls back UCI"          "$(grep -cF 'admin_user=$CRED_USER' "$SH")" "1"
check "min 8 chars enforced in script"  "$(grep -cF '${#pass} -lt 8' "$SH")" "1"
check "verify after restart clears RL"  "$(grep -cF 'clears AGH'"'"'s in-memory login rate limiter' "$SH")" "1"
check "UI hint says changes take effect" "$(grep -cF '之后可随时在此更改' "$CFG")" "1"
check "UI validates >= 8 chars"        "$(grep -cF '管理密码至少 8 个字符' "$CFG")" "1"

MERGE="$WORK/merge.yaml"
cat > "$MERGE" <<'MERGE_EOF'
users:
  - name: admin
    password: OLDHASH
dns:
  port: 5335
filters:
  - enabled: true
MERGE_EOF
merge_users "$MERGE" "$(printf 'users:\n  - name: admin\n    password: NEWHASH')"
check "merge replaces password hash"   "$(grep -cF 'NEWHASH' "$MERGE")" "1"
check "merge drops old hash"           "$(grep -cF 'OLDHASH' "$MERGE")" "0"
check "merge keeps dns/filters"        "$(grep -cE '^  port: 5335$|^filters:' "$MERGE")" "2"

rm -rf "$WORK" 2>/dev/null || true
if [ "$FAIL" -eq 0 ]; then
    echo "ALL CHECKS PASSED"
else
    echo "SOME CHECKS FAILED"
fi
exit "$FAIL"
