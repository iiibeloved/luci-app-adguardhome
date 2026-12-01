#!/bin/sh
# AdGuard Home Docker manager (iStoreOS / OpenWrt)
# Install flow mirrors Home Assistant: IPK only installs this script + LuCI;
# the container is actually pulled and deployed when the page clicks Install.
#
# Actions: install / upgrade / rm / start / stop / restart / status / port
#          refresh  (manually refresh black+white filter subscriptions)

ACTION=${1}
shift 1

CONTAINER="adguardhome"
UCI_CFG="adguardhome"

uci_get() { uci -q get "${UCI_CFG}.@${UCI_CFG}[0].$1" 2>/dev/null; }

log() { echo "[adguardhome] $*"; }

# Pull image, with iStoreEnhance acceleration hint on failure (same as HA)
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

# Give port 53 to AdGuard Home by moving dnsmasq to 5353 (idempotent, backup once)
prepare_dns() {
    local dns_port=$(uci_get dns_port); dns_port=${dns_port:-53}
    [ "$dns_port" = "53" ] || return 0
    local cur=$(uci -q get dhcp.@dnsmasq[0].port 2>/dev/null)
    if [ "$cur" = "5353" ]; then
        log "dnsmasq already on 5353"
        return 0
    fi
    local bak="/etc/config/dhcp.bak-adguardhome-$(date +%Y%m%d%H%M%S)"
    cp /etc/config/dhcp "$bak" 2>/dev/null && log "dnsmasq config backup: $bak"
    uci set dhcp.@dnsmasq[0].port="5353"
    uci commit dhcp
    /etc/init.d/dnsmasq restart >/dev/null 2>&1
    log "dnsmasq moved to 5353, port 53 freed"
}

# Post-init configuration of AdGuard Home via its API (Basic Auth).
# Idempotent: skips subscriptions whose URL is already present.
configure_agh() {
    local webport="$1" user="$2" pass="$3" interval="$4" conf="$5" dnsport="$6"
    dnsport=${dnsport:-53}
    local api="http://127.0.0.1:${webport}/control"
    local auth="-u ${user}:${pass}"
    local cfgyaml="${conf}/conf/AdGuardHome.yaml"

    # Wait for the web service to listen (root page answers even before first-run wizard)
    local i=0
    while [ $i -lt 30 ]; do
        curl -s --max-time 2 -o /dev/null "http://127.0.0.1:${webport}/" && break
        i=$((i+1)); sleep 1
    done

    # First-run wizard (v1.0.0 endpoint). Skip if a config file already exists.
    if [ ! -f "$cfgyaml" ]; then
        log "first-run: initializing AdGuard Home"
        curl -s --max-time 10 -X POST "${api}/install/configure" \
            -H "Content-Type: application/json" \
            -d "{\"web\":{\"ip\":\"0.0.0.0\",\"port\":${webport}},\"dns\":{\"ip\":\"0.0.0.0\",\"port\":${dnsport}},\"language\":\"zh-cn\",\"username\":\"${user}\",\"password\":\"${pass}\"}" \
            >/dev/null 2>&1
        sleep 3
    else
        log "existing config detected, skipping first-run wizard"
    fi

    # --- Upstream DNS: domestic DoH (anti-pollution) + fallback + local PTR ---
    curl -s --max-time 15 ${auth} -X POST "${api}/dns_config" \
        -H "Content-Type: application/json" \
        -d '{"upstream_dns":["https://doh.pub/dns-query","https://dns.alidns.com/dns-query"],"fallback_dns":["223.5.5.5","119.29.29.29"],"bootstrap_dns":["223.5.5.5","119.29.29.29"],"local_ptr_upstreams":["127.0.0.1:5353"]}' \
        >/dev/null 2>&1 || log "warn: upstream DNS config failed"

    # EDNS client subnet + 100MB cache must be patched in YAML (v1.0.0 API ignores EDNS)
    if [ -f "$cfgyaml" ]; then
        awk '
          /^  edns_client_subnet:/ {inb=1; print; next}
          inb && /^  [a-z]/ {inb=0}
          inb && /^    enabled:/ && !done {sub(/false/,"true"); done=1} {print}
        ' "$cfgyaml" > "${cfgyaml}.agh.tmp" && mv "${cfgyaml}.agh.tmp" "$cfgyaml"
        sed -i 's/^  cache_size:.*/  cache_size: 104857600/' "$cfgyaml" 2>/dev/null
    fi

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

    # Update interval written into YAML (v1.0.0 has no config_interval endpoint)
    [ -f "$cfgyaml" ] && sed -i "s/^  filters_update_interval:.*/  filters_update_interval: ${interval}/" "$cfgyaml" 2>/dev/null

    log "configuration applied; refreshing subscriptions (may take ~20s)"
    curl -s --max-time 120 ${auth} -X POST "${api}/filtering/refresh" \
        -H "Content-Type: application/json" -d '{}' >/dev/null 2>&1 || log "warn: initial refresh timed out"

    docker restart "$CONTAINER" >/dev/null 2>&1
    log "done"
}

do_install() {
    local image=$(uci_get image_name); image=${image:-adguard/adguardhome:latest}
    local config=$(uci_get config_path)
    local webport=$(uci_get web_port); webport=${webport:-3000}
    local dnsport=$(uci_get dns_port); dnsport=${dnsport:-53}
    local user=$(uci_get admin_user); user=${user:-admin}
    local pass=$(uci_get admin_pass); pass=${pass:-Adg20261201}
    local interval=$(uci_get update_interval); interval=${interval:-24}

    if [ -z "$config" ]; then
        log "config path is empty! Set it on the page first."
        exit 1
    fi
    mkdir -p "$config/work" "$config/conf" 2>/dev/null

    prepare_dns
    pull_image "$image" || exit 1

    docker rm -f "$CONTAINER" >/dev/null 2>&1
    log "starting container"
    docker run -d --name "$CONTAINER" --restart unless-stopped --network host \
        -v "$config/work:/opt/adguardhome/work" \
        -v "$config/conf:/opt/adguardhome/conf" \
        "$image" >/dev/null 2>&1 || { log "docker run failed"; exit 1; }

    sleep 3
    configure_agh "$webport" "$user" "$pass" "$interval" "$config" "$dnsport"
}

do_install_from_existing() {
    # Re-apply configuration to an already-running container (used by upgrade)
    local config=$(uci_get config_path)
    local webport=$(uci_get web_port); webport=${webport:-3000}
    local user=$(uci_get admin_user); user=${user:-admin}
    local pass=$(uci_get admin_pass); pass=${pass:-Adg20261201}
    local interval=$(uci_get update_interval); interval=${interval:-24}
    [ -n "$config" ] || { log "config path empty"; exit 1; }
    local dnsport=$(uci_get dns_port); dnsport=${dnsport:-53}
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
    refresh)
        r_webport=$(uci_get web_port); r_webport=${r_webport:-3000}
        r_user=$(uci_get admin_user); r_user=${r_user:-admin}
        r_pass=$(uci_get admin_pass); r_pass=${r_pass:-Adg20261201}
        curl -s --max-time 120 -u "${r_user}:${r_pass}" -X POST \
            "http://127.0.0.1:${r_webport}/control/filtering/refresh" \
            -H "Content-Type: application/json" -d '{}'
        ;;
    *)
        echo "usage: $0 {install|upgrade|reconfigure|rm|start|stop|restart|status|port|refresh}"
        exit 1
        ;;
esac
