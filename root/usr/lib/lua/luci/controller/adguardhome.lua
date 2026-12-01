-- LuCI controller for AdGuard Home (Docker)
-- Menu entry + CBI config page (HA-style install-on-page) + live status / refresh RPC.

module("luci.controller.adguardhome", package.seeall)

function index()
    -- Main entry: alias to the config page (same pattern as Home Assistant)
    -- Keep the top-level entry on ONE line: luci-app-menusort <= 1.0.8 scans
    -- controller entries line-by-line for the _("title") and the order number.
    entry({"admin", "services", "adguardhome"}, alias("admin", "services", "adguardhome", "config"), _("AdGuard Home"), 45).dependent = true

    -- Config page: taskd.docker_map supplies Install/Upgrade/Start/Stop/Remove buttons
    entry({"admin", "services", "adguardhome", "config"},
          cbi("adguardhome/config"), _("Config"), 10).leaf = true

    -- RPC: live status (container + AGH filter counts), consumed by status.htm
    entry({"admin", "services", "adguardhome", "rpc", "status"},
          call("rpc_status")).leaf = true

    -- RPC: manually refresh all black/white subscription lists
    entry({"admin", "services", "adguardhome", "rpc", "refresh"},
          call("rpc_refresh")).leaf = true
end

-- Run a shell command and return trimmed stdout
local function sh(cmd)
    local f = io.popen(cmd .. " 2>/dev/null")
    if not f then return "" end
    local out = f:read("*a")
    f:close()
    return (out or ""):gsub("^%s+", ""):gsub("%s+$", "")
end

-- Read a value from the UCI config (falls back to defaults)
local function uci_val(key, default)
    local v = sh("uci -q get adguardhome.@adguardhome[0]." .. key)
    if v == "" then return default end
    return v
end

-- Query AdGuard Home API with HTTP Basic Auth
local function agh_api(webport, user, pass, path, post, timeout)
    local extra = post and '-X POST -H "Content-Type: application/json" -d \'{}\'' or ""
    local t = timeout or 12
    local cmd = string.format('curl -s --max-time %d -u %s:%s %s "http://127.0.0.1:%d%s"',
        t, user, pass, extra, webport, path)
    return sh(cmd)
end

-- Sum every "rules_count":N in a JSON fragment
local function sum_rules(fragment)
    local total = 0
    for n in fragment:gmatch('"rules_count"%s*:%s*(%d+)') do
        total = total + tonumber(n)
    end
    return total
end

-- Split black/white rule totals from /control/filtering/status JSON
local function filter_totals(fstatus)
    local black, white = 0, 0
    if fstatus and #fstatus > 0 then
        local wi = fstatus:find('"whitelist_filters"', 1, true)
        local bpart = wi and fstatus:sub(1, wi - 1) or fstatus
        local wpart = wi and fstatus:sub(wi) or ""
        black = sum_rules(bpart)
        white = sum_rules(wpart)
    end
    return black, white
end

function rpc_status()
    local http = require "luci.http"
    http.prepare_content("application/json")

    local webport = tonumber(uci_val("web_port", "3000")) or 3000
    local user = uci_val("admin_user", "admin")
    local pass = uci_val("admin_pass", "Adg20261201")

    local container = sh("docker inspect -f '{{.State.Status}}' adguardhome 2>/dev/null")
    local started   = sh("docker inspect -f '{{.State.StartedAt}}' adguardhome 2>/dev/null")
    local image     = sh("docker inspect -f '{{.Config.Image}}' adguardhome 2>/dev/null")
    local version   = sh("docker exec adguardhome /opt/adguardhome/AdGuardHome --version 2>/dev/null | head -1")
    local restarts  = sh("docker inspect -f '{{.RestartCount}}' adguardhome 2>/dev/null")
    local policy    = sh("docker inspect -f '{{.HostConfig.RestartPolicy.Name}}' adguardhome 2>/dev/null")

    local fstatus = agh_api(webport, user, pass, "/control/filtering/status")
    local black, white = filter_totals(fstatus)
    local interval = uci_val("update_interval", "24")
    local dnsport  = uci_val("dns_port", "5335")
    local ptrport  = uci_val("ptr_upstream_port", "auto")

    http.write_json({
        ok = true,
        dns_port = dnsport,
        ptr_upstream_port = (ptrport == "" and "auto" or ptrport),
        running = (container == "running"),
        container = container,
        started = started,
        image = image,
        version = version,
        restart_count = restarts,
        restart_policy = policy,
        black_rules = black,
        white_rules = white,
        update_interval_hours = interval
    })
end

-- Trigger a synchronous refresh of all filter subscriptions (~20-40s)
function rpc_refresh()
    local http = require "luci.http"
    http.prepare_content("application/json")

    local webport = tonumber(uci_val("web_port", "3000")) or 3000
    local user = uci_val("admin_user", "admin")
    local pass = uci_val("admin_pass", "Adg20261201")

    local container = sh("docker inspect -f '{{.State.Status}}' adguardhome 2>/dev/null")
    if container ~= "running" then
        http.write_json({ ok = false, msg = "AdGuard Home 容器未运行" })
        return
    end

    agh_api(webport, user, pass, "/control/filtering/refresh", true, 100)

    local fstatus = agh_api(webport, user, pass, "/control/filtering/status")
    local black, white = filter_totals(fstatus)

    http.write_json({
        ok = true,
        msg = "全部订阅源更新完成",
        black_rules = black,
        white_rules = white,
        time = os.date("%Y-%m-%d %H:%M:%S")
    })
end
