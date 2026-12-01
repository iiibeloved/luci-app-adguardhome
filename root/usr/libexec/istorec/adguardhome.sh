#!/bin/sh
# AdGuard Home Docker manager (iStoreOS / OpenWrt)
# Install flow mirrors Home Assistant: IPK only installs this script + LuCI;
# the container is actually pulled and deployed when the page clicks Install.
#
# Actions: install / upgrade / reconfigure / rm / start / stop / restart /
#          status / port / dnsport / refresh
#
# Port model (v1.0.2):
#   dnsmasq STAYS on :53 and is the only DNS server advertised by DHCP
#   (dnsmasq advertises its own LAN address, so a LAN IP change needs no edit).
#   dnsmasq forwards to AdGuard Home on 127.0.0.1#<dns_port>, with public DNS
#   as fallback when AGH is down.  <dns_port> comes from UCI and is the single
#   source of truth: it is re-applied to dnsmasq, AdGuardHome.yaml and the AGH
#   API on EVERY install / upgrade / reconfigure - not just the first run.

ACTION=${1}
shift 1

CONTAINER="adguardhome"
UCI_CFG="adguardhome"

# 53 is dnsmasq's port, 5353 is IANA mDNS (avahi-daemon on iStoreOS).
# Neither can be used by AdGuard Home.
DEFAULT_DNS_PORT="5335"
FALLBACK_DNS_1="223.5.5.5"
FALLBACK_DNS_2="119.29.29.29"

uci_get() { uci -q get "${UCI_CFG}.@${UCI_CFG}[0].$1" 2>/dev/null; }

log() { echo "[adguardhome] $*"; }
# Warnings emitted from functions whose stdout is captured via $(...) MUST go
# to stderr, otherwise they become part of the returned port value.
log_err() { echo "[adguardhome] $*" >&2; }

# ---- single source of truth for the AdGuard Home DNS listen port ------------
get_dns_port() {
    local p
    p=$(uci_get dns_port)
    p=${p:-$DEFAULT_DNS_PORT}
    case "$p" in
        ''|*[!0-9]*) p=$DEFAULT_DNS_PORT ;;
    esac
    if [ "$p" -lt 1 ] || [ "$p" -gt 65535 ] || [ "$p" = "53" ] || [ "$p" = "5353" ]; then
        log_err "invalid dns_port '$p' (53=dnsmasq, 5353=mDNS); using $DEFAULT_DNS_PORT"
        p=$DEFAULT_DNS_PORT
    fi
    # AGH binds TCP (web UI) and UDP (DNS); sharing a port is unsafe.
    local webp
    webp=$(uci_get web_port); webp=${webp:-3000}
    if [ "$p" = "$webp" ]; then
        log_err "dns_port conflicts with web_port ($webp)"
        for cand in 5335 5336 5337 5354; do
            if [ "$cand" != "$webp" ]; then p=$cand; break; fi
        done
        log_err "using fallback dns port $p"
    fi
    echo "$p"
}

# Port used by AdGuard Home for local PTR (reverse) lookups.
#   empty / auto  -> follow the port dnsmasq actually listens on (normally 53)
#   dns / follow  -> follow dns_port (explicit user override, may loop)
#   numeric       -> use it verbatim
# PTR must NOT point at AGH itself, otherwise reverse queries loop back to it.
get_ptr_port() {
    local dnsport="$1" p
    p=$(uci_get ptr_upstream_port)
    case "$p" in
        ''|auto)
            p=$(uci -q get dhcp.@dnsmasq[0].port 2>/dev/null)
            p=${p:-53}
            ;;
        dns|follow)
            p="$dnsport"
            log_err "warn: PTR upstream follows dns_port ($dnsport); local reverse lookups may loop"
            ;;
    esac
    case "$p" in
        ''|*[!0-9]*) p=53 ;;
    esac
    if [ "$p" -lt 1 ] || [ "$p" -gt 65535 ]; then p=53; fi
    echo "$p"
}

# An upgrade from v1.0.0/v1.0.1 may have lost config_path because those ipks
# did not declare conffiles. Recover it from the container's bind mount and
# write it back, so the page works without asking the user to re-enter it.
resolve_config_path() {
    local c
    c=$(uci_get config_path)
    if [ -z "$c" ] && command -v docker >/dev/null 2>&1; then
        c=$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/opt/adguardhome/conf"}}{{.Source}}{{end}}{{end}}' "$CONTAINER" 2>/dev/null)
        c=${c%/conf}
        if [ -n "$c" ] && [ -d "$c/conf" ]; then
            uci set "${UCI_CFG}.@${UCI_CFG}[0].config_path=$c"
            uci commit "$UCI_CFG"
            log_err "recovered config_path from container mount: $c"
        else
            c=""
        fi
    fi
    echo "$c"
}

pull_image() {
    local image="$1"
    log "docker pull ${image}"
    if docker pull "$image"; then
        return 0
    fi
    local is_install=$(command -v iStoreEnhance)
    local is_run=$(pgrep iStoreEnhance 2>/dev/null)
    if [ -n "$is_run" ]; then
        log "download failed: iStoreEnhance mirror issue"
    elif [ -z "$is_install" ]; then
        log "download failed: install iStoreEnhance to speed up Docker images"
    else
        log "download failed: enable iStoreEnhance to speed up Docker images"
    fi
    return 1
}

# Keep dnsmasq on :53, make AGH the preferred upstream and public DNS the
# fallback. No DHCP option 6 anywhere: dnsmasq auto-advertises its LAN IP,
# which is what makes the whole setup survive LAN IP / PPPoE changes.
prepare_dns() {
    local dnsport="$1"
    if [ "$(uci -q get dhcp.@dnsmasq[0].noresolv 2>/dev/null)" != "1" ]; then
        local bak="/etc/config/dhcp.bak-adguardhome-$(date +%Y%m%d%H%M%S)"
        cp /etc/config/dhcp "$bak" 2>/dev/null && log "dnsmasq config backup: $bak"
    fi
    uci -q delete dhcp.@dnsmasq[0].port            # back to the default 53
    uci -q delete dhcp.lan.dhcp_option             # never hardcode a DNS address
    uci -q delete dhcp.@dnsmasq[0].server
    uci add_list dhcp.@dnsmasq[0].server="127.0.0.1#${dnsport}"
    uci add_list dhcp.@dnsmasq[0].server="$FALLBACK_DNS_1"
    uci add_list dhcp.@dnsmasq[0].server="$FALLBACK_DNS_2"
    uci set dhcp.@dnsmasq[0].noresolv='1'
    uci set dhcp.@dnsmasq[0].strictorder='1'
    uci commit dhcp
    /etc/init.d/dnsmasq restart >/dev/null 2>&1
    log "dnsmasq:53 -> 127.0.0.1#${dnsport} (AGH), fallback ${FALLBACK_DNS_1}/${FALLBACK_DNS_2}"
}

# AdGuard Home has no API for its own DNS listen port - it lives in YAML only.
# Re-apply it on EVERY run so changing the UI field always takes effect.
# Call while the container is STOPPED: a running AGH serialises its in-memory
# config back to the file and would silently restore the old port.
sync_yaml() {
    local cfgyaml="$1" dnsport="$2" ptrport="$3" interval="$4"
    [ -f "$cfgyaml" ] || { log "yaml not found, skip sync: $cfgyaml"; return 0; }

    awk -v dp="$dnsport" -v pp="$ptrport" '
      /^dns:/ { indns=1; inptr=0; print; next }
      indns && /^[a-z_]+:/ { indns=0; inptr=0 }
      indns && /^  port:[[:space:]]*[0-9]+[[:space:]]*$/ { sub(/[0-9]+/, dp) }
      indns && /^  local_ptr_upstreams:/ { inptr=1; print; next }
      inptr && /^    - / {
          sub(/127\.0\.0\.1:[0-9]+/, "127.0.0.1:" pp)
          print; next
      }
      inptr { inptr=0 }
      { print }
    ' "$cfgyaml" > "${cfgyaml}.agh.tmp" && mv "${cfgyaml}.agh.tmp" "$cfgyaml"

    # EDNS client subnet + 100MB cache (AGH API does not expose these)
    awk '
      /^  edns_client_subnet:/ {inb=1; print; next}
      inb && /^  [a-z]/ {inb=0}
      inb && /^    enabled:/ && !done {sub(/false/,"true"); done=1} {print}
    ' "$cfgyaml" > "${cfgyaml}.agh.tmp" && mv "${cfgyaml}.agh.tmp" "$cfgyaml"
    sed -i 's/^  cache_size:.*/  cache_size: 104857600/' "$cfgyaml" 2>/dev/null

    # Filter update interval (no API in AGH v1.0.0)
    sed -i "s/^  filters_update_interval:.*/  filters_update_interval: ${interval}/" "$cfgyaml" 2>/dev/null

    log "yaml synced: dns.port=${dnsport}, local_ptr_upstreams=127.0.0.1:${ptrport}"
}

# ---- admin credentials -----------------------------------------------------
# AdGuard Home has NO password-change API: PUT /control/profile/update only
# accepts name/language/theme and silently ignores a "password" field (tested
# against AGH v1.0.0). The password is stored as a bcrypt hash in YAML, and
# neither busybox nor openssl on OpenWrt can generate one. The only supported
# way is AGH's own first-run wizard, which becomes available again when the
# "users:" block is removed from AdGuardHome.yaml (that is also the procedure
# documented on AGH's forgot_password page).
CRED_FILE=""
CRED_USER=""
CRED_PASS=""

json_escape() {
    printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
}

# 0 when the AGH API accepts these credentials. Short retry loop so a slow
# web service is not mistaken for a password mismatch.
auth_ok() {
    local webport="$1" user="$2" pass="$3" i=0 code
    while [ $i -lt 3 ]; do
        code=$(curl -s --max-time 5 -o /dev/null -w '%{http_code}' \
            -u "${user}:${pass}" "http://127.0.0.1:${webport}/control/status" 2>/dev/null)
        [ "$code" = "200" ] && return 0
        i=$((i+1))
        sleep 2
    done
    return 1
}

# Remember the credentials AGH currently accepts so a failed password change
# can be rolled back instead of locking the plugin out of the API.
cred_load() {
    CRED_USER=""; CRED_PASS=""
    [ -n "$CRED_FILE" ] && [ -f "$CRED_FILE" ] || return 1
    CRED_USER=$(sed -n 's/^admin_user=//p' "$CRED_FILE" | head -1)
    CRED_PASS=$(sed -n 's/^admin_pass=//p' "$CRED_FILE" | head -1)
    [ -n "$CRED_PASS" ]
}
cred_save() {
    [ -n "$CRED_FILE" ] || return 0
    ( umask 077; printf 'admin_user=%s\nadmin_pass=%s\n' "$1" "$2" > "$CRED_FILE" )
    chmod 600 "$CRED_FILE" 2>/dev/null
}

# AGH v1.0.0 decides "first run" by whether AdGuardHome.yaml EXISTS at all
# (detectFirstRun). To let the wizard hash a new password we temporarily move
# the real config aside, then merge the freshly generated users: block back
# into the original YAML so filters/subscriptions/ports are left untouched.
extract_users() {
    awk '/^users:/{f=1} f&&/^[a-z_]+:/&&!/^users:/{exit} f' "$1"
}
merge_users() {
    local f="$1" block="$2"
    awk -v nu="$block" '
      /^users:/ { skip=1; print nu; next }
      skip && /^[a-z_]+:/ { skip=0 }
      skip { next }
      { print }
    ' "$f" > "${f}.agh.tmp" && mv "${f}.agh.tmp" "$f"
}

# Prints the HTTP status of the first-run wizard call.
apply_credentials() {
    local webport="$1" user="$2" pass="$3" dnsport="$4"
    local ju jp
    ju=$(json_escape "$user")
    jp=$(json_escape "$pass")
    curl -s --max-time 20 -o /tmp/agh-configure.out -w '%{http_code}' \
        -X POST "http://127.0.0.1:${webport}/control/install/configure" \
        -H "Content-Type: application/json" \
        -d "{\"web\":{\"ip\":\"0.0.0.0\",\"port\":${webport}},\"dns\":{\"ip\":\"0.0.0.0\",\"port\":${dnsport}},\"language\":\"zh-cn\",\"username\":\"${ju}\",\"password\":\"${jp}\"}" \
        2>/dev/null
}

# Post-init configuration via the AdGuard Home API (Basic Auth).
# Idempotent: skips subscriptions whose URL is already present.
configure_agh() {
    local webport="$1" user="$2" pass="$3" interval="$4" conf="$5" dnsport="$6"
    dnsport=${dnsport:-$DEFAULT_DNS_PORT}
    local ptrport=$(get_ptr_port "$dnsport")
    local api="http://127.0.0.1:${webport}/control"
    local cfgyaml="${conf}/conf/AdGuardHome.yaml"
    local auth_user="$user" auth_pass="$pass"
    CRED_FILE="${conf}/conf/.agh-credentials"

    wait_web() {
        local i=0
        while [ $i -lt 30 ]; do
            curl -s --max-time 2 -o /dev/null "http://127.0.0.1:${webport}/" && return 0
            i=$((i+1)); sleep 1
        done
        return 1
    }

    wait_web || log "warn: web service not ready, continuing"

    # Credentials are re-applied whenever they differ from the ones last
    # written, so changing 管理账号 / 管理密码 and clicking 升级/应用 works.
    # The state file is checked first: AGH rate-limits failed logins per IP for
    # 15 minutes, so an API probe alone could be a false negative.
    local firstrun=0 need_creds=0
    [ -f "$cfgyaml" ] || firstrun=1
    if [ "$firstrun" = "1" ]; then
        need_creds=1
    elif cred_load && [ "$CRED_USER" = "$user" ] && [ "$CRED_PASS" = "$pass" ]; then
        log "admin credentials unchanged (state file)"
    elif auth_ok "$webport" "$user" "$pass"; then
        log "admin credentials already valid"
        cred_save "$user" "$pass"
    else
        need_creds=1
        log "admin credentials changed -> re-applying via first-run wizard"
    fi

    # AGH rejects passwords shorter than 8 characters (HTTP 422). Fail early
    # instead of ending up with UCI and AGH disagreeing.
    if [ "$need_creds" = "1" ] && [ ${#pass} -lt 8 ]; then
        log "ERROR: admin password must be at least 8 characters; keeping current credentials"
        need_creds=0
        if cred_load; then
            auth_user="$CRED_USER"; auth_pass="$CRED_PASS"
        fi
    fi

    local cred_code="" cred_bak="" cred_fresh=""
    if [ "$need_creds" = "1" ]; then
        cred_bak="${cfgyaml}.agh-precred.bak"
        cred_fresh="${cfgyaml}.agh-firstrun"
        if [ "$firstrun" = "0" ]; then
            # Stop, hide the real config (AGH then registers the install
            # handlers), let the wizard write a fresh YAML containing the
            # bcrypt hash of the new password.
            docker stop "$CONTAINER" >/dev/null 2>&1
            cp "$cfgyaml" "$cred_bak" 2>/dev/null
            mv "$cfgyaml" "$cred_fresh" 2>/dev/null
            docker start "$CONTAINER" >/dev/null 2>&1
            wait_web || log "warn: web service did not come back after restart"
        fi
        log "first-run wizard: setting admin user '${user}' on dns port ${dnsport}"
        cred_code=$(apply_credentials "$webport" "$user" "$pass" "$dnsport")
        log "first-run wizard HTTP ${cred_code}"
        if [ "$firstrun" = "0" ] && [ "$cred_code" = "200" ]; then
            docker stop "$CONTAINER" >/dev/null 2>&1
            local new_users
            new_users=$(extract_users "$cfgyaml")
            if [ -n "$new_users" ] && [ -f "$cred_bak" ]; then
                cp "$cred_bak" "$cfgyaml"
                merge_users "$cfgyaml" "$new_users"
                log "new users block merged into the original YAML"
            else
                log "warn: wizard did not produce a users block; restoring original config"
                cp "$cred_bak" "$cfgyaml"
                cred_code="merge-failed"
            fi
            rm -f "$cred_fresh"
            docker start "$CONTAINER" >/dev/null 2>&1
            wait_web || log "warn: web service did not come back after restart"
        fi
        sleep 2
    fi

    # Stop -> patch YAML -> start. This guarantees the new dns.port is what
    # AGH loads into memory, and also clears AGH's in-memory login rate limiter
    # so the credential check below cannot be a false negative.
    if docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx "$CONTAINER"; then
        docker stop "$CONTAINER" >/dev/null 2>&1
        sleep 1
        sync_yaml "$cfgyaml" "$dnsport" "$ptrport" "$interval"
        docker start "$CONTAINER" >/dev/null 2>&1
        wait_web || log "warn: web service did not come back after restart"
    else
        log "warn: container missing, patching YAML only"
        sync_yaml "$cfgyaml" "$dnsport" "$ptrport" "$interval"
    fi

    if [ "$need_creds" = "1" ]; then
        if [ "$cred_code" = "200" ] && auth_ok "$webport" "$user" "$pass"; then
            log "admin credentials applied; new password is active on :${webport}"
            cred_save "$user" "$pass"
        else
            log "ERROR: could not apply new admin credentials (HTTP ${cred_code}); rolling back"
            if [ -f "$cred_bak" ]; then
                docker stop "$CONTAINER" >/dev/null 2>&1
                cp "$cred_bak" "$cfgyaml"
                docker start "$CONTAINER" >/dev/null 2>&1
                wait_web || true
            fi
            rm -f "$cred_fresh"
            if cred_load; then
                uci set "${UCI_CFG}.@${UCI_CFG}[0].admin_user=$CRED_USER"
                uci set "${UCI_CFG}.@${UCI_CFG}[0].admin_pass=$CRED_PASS"
                uci commit "$UCI_CFG"
                auth_user="$CRED_USER"; auth_pass="$CRED_PASS"
            fi
        fi
        rm -f "$cred_bak" /tmp/agh-configure.out
    else
        cred_save "$user" "$pass"
    fi

    local auth="-u ${auth_user}:${auth_pass}"

    # --- Upstream DNS: domestic DoH (anti-pollution) + fallback + local PTR ---
    # local_ptr_upstreams is rebuilt on EVERY run from the same UCI value.
    curl -s --max-time 15 ${auth} -X POST "${api}/dns_config" \
        -H "Content-Type: application/json" \
        -d "{\"upstream_dns\":[\"https://doh.pub/dns-query\",\"https://dns.alidns.com/dns-query\"],\"fallback_dns\":[\"${FALLBACK_DNS_1}\",\"${FALLBACK_DNS_2}\"],\"bootstrap_dns\":[\"${FALLBACK_DNS_1}\",\"${FALLBACK_DNS_2}\"],\"local_ptr_upstreams\":[\"127.0.0.1:${ptrport}\"]}" \
        >/dev/null 2>&1 || log "warn: upstream DNS config failed"

    # --- Filter subscriptions: 3 black + 3 white, all managed/updatable ---
    # Exact URLs (idempotent: remove by URL first, ignore "not found" errors)
    F_ANTIAD="https://anti-ad.net/easylist.txt"
    F_ADBLOCKDNS="https://cdn.jsdelivr.net/gh/217heidai/adblockfilters@main/rules/adblockdns.txt"
    F_AGHDNS="https://cdn.jsdelivr.net/gh/AdguardTeam/FiltersRegistry@master/filters/filter_15_DnsFilter/filter.txt"
    F_WHITESELF="https://gh-proxy.com/https://raw.githubusercontent.com/iiibeloved/AdguardHome-Rules/main/documents/adguard-whitelist.txt"
    F_WHITEGEN="https://gh-proxy.com/https://github.com/zhuanshenlikaini/AdguardHome-Rules/releases/download/stable-latest/White.txt"
    F_WHITEADB="https://cdn.jsdelivr.net/gh/217heidai/adblockfilters@main/rules/white.txt"

    add_filter() {
        local url="$1" name="$2" white="$3"
        # Skip if already present (add_url would return "url already exists")
        local cur
        cur=$(curl -s --max-time 10 ${auth} "${api}/filtering/status" 2>/dev/null)
        case "$cur" in *"$url"*) log "filter exists: ${name}"; return 0 ;; esac
        curl -s --max-time 30 ${auth} -X POST "${api}/filtering/add_url" \
            -H "Content-Type: application/json" \
            -d "{\"url\":\"${url}\",\"name\":\"${name}\",\"whitelist\":${white}}" >/dev/null 2>&1 \
            && log "added filter: ${name}" || log "warn: add filter failed: ${name}"
    }
    add_filter "$F_ANTIAD" "Anti-AD" false
    add_filter "$F_ADBLOCKDNS" "AdblockDNS" false
    add_filter "$F_AGHDNS" "AdGuard-DNS-Filter" false
    add_filter "$F_WHITESELF" "AdGuard-Whitelist-Self" true
    add_filter "$F_WHITEGEN" "AdGuard-Whitelist-General" true
    add_filter "$F_WHITEADB" "AdblockDNS-White" true

    log "configuration applied; refreshing subscriptions (may take ~20s)"
    curl -s --max-time 120 ${auth} -X POST "${api}/filtering/refresh" \
        -H "Content-Type: application/json" -d '{}' >/dev/null 2>&1 || log "warn: initial refresh timed out"

    log "done: dnsmasq:53 -> AGH:${dnsport}; PTR -> 127.0.0.1:${ptrport}"
}

do_install() {
    local image=$(uci_get image_name); image=${image:-adguard/adguardhome:latest}
    local config=$(resolve_config_path)
    local webport=$(uci_get web_port); webport=${webport:-3000}
    local dnsport=$(get_dns_port)
    local user=$(uci_get admin_user); user=${user:-admin}
    local pass=$(uci_get admin_pass); pass=${pass:-Adg20261201}
    local interval=$(uci_get update_interval); interval=${interval:-24}

    if [ -z "$config" ]; then
        log "config path is empty! Set it on the page first."
        exit 1
    fi
    mkdir -p "$config/work" "$config/conf" 2>/dev/null

    prepare_dns "$dnsport"
    pull_image "$image" || exit 1

    docker rm -f "$CONTAINER" >/dev/null 2>&1
    log "starting container (dns port ${dnsport})"
    docker run -d --name "$CONTAINER" --restart unless-stopped --network host \
        -v "$config/work:/opt/adguardhome/work" \
        -v "$config/conf:/opt/adguardhome/conf" \
        "$image" >/dev/null 2>&1 || { log "docker run failed"; exit 1; }

    sleep 3
    configure_agh "$webport" "$user" "$pass" "$interval" "$config" "$dnsport"
}

do_install_from_existing() {
    # Re-apply the current configuration without rebuilding the container.
    # Port changes must also refresh dnsmasq's upstream, hence prepare_dns here.
    local config=$(resolve_config_path)
    local webport=$(uci_get web_port); webport=${webport:-3000}
    local dnsport=$(get_dns_port)
    local user=$(uci_get admin_user); user=${user:-admin}
    local pass=$(uci_get admin_pass); pass=${pass:-Adg20261201}
    local interval=$(uci_get update_interval); interval=${interval:-24}
    [ -n "$config" ] || { log "config path empty"; exit 1; }
    prepare_dns "$dnsport"
    configure_agh "$webport" "$user" "$pass" "$interval" "$config" "$dnsport"
}

case "$ACTION" in
    install)
        do_install
        ;;
    upgrade)
        # Like HA: upgrade rebuilds the container from the (possibly new) image
        do_install
        ;;
    reconfigure)
        do_install_from_existing
        ;;
    rm)
        docker rm -f "$CONTAINER"
        ;;
    start|stop|restart)
        docker "$ACTION" "$CONTAINER"
        ;;
    status)
        docker ps --all -f "name=^/${CONTAINER}$" --format '{{.State}}'
        ;;
    port)
        p=$(uci_get web_port); p=${p:-3000}
        echo "$p"
        ;;
    dnsport)
        get_dns_port
        ;;
    refresh)
        r_webport=$(uci_get web_port); r_webport=${r_webport:-3000}
        r_user=$(uci_get admin_user); r_user=${r_user:-admin}
        r_pass=$(uci_get admin_pass); r_pass=${r_pass:-Adg20261201}
        curl -s --max-time 120 -u "${r_user}:${r_pass}" -X POST \
            "http://127.0.0.1:${r_webport}/control/filtering/refresh" \
            -H "Content-Type: application/json" -d '{}'
        ;;
    *)
        echo "usage: $0 {install|upgrade|reconfigure|rm|start|stop|restart|status|port|dnsport|refresh}"
        exit 1
        ;;
esac
