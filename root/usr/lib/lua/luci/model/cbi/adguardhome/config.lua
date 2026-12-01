--[[
LuCI - Lua Configuration Interface
AdGuard Home (Docker) - config page modelled on Home Assistant's docker_map:
installing the IPK only adds this menu; the container is deployed when the
user clicks "Install" here after choosing a config path.
]]--

local taskd = require "luci.model.tasks"
local agh_model = require "luci.model.adguardhome"
local m, s, o

m = taskd.docker_map("adguardhome", "adguardhome", "/usr/libexec/istorec/adguardhome.sh",
    translate("AdGuard Home"),
    translate("网络级去广告与 DNS 过滤服务。安装本插件仅添加服务菜单，不会立即部署容器。请在下方配置目录后点击「安装/升级·应用」拉取镜像并部署：容器未安装时按钮显示为「安装」，已安装时显示为「升级/应用」（可重新应用配置）。"))

-- Service status + quick actions (beautified template)
s = m:section(SimpleSection, translate("服务状态"), translate("容器运行状态与快捷操作"))
s:append(Template("adguardhome/status"))

-- Setup section: parameters are re-applied on every install / upgrade
s = m:section(TypedSection, "adguardhome", translate("安装配置"),
    translate("参数在每次「安装 / 升级·应用 / 重新应用」时都会自动同步到 dnsmasq、AdGuardHome.yaml 与 AGH API；修改端口后点一次「升级/应用」即可生效，无需手动改配置文件。dnsmasq 固定占用 53 并把查询转发给 AdGuard Home，DHCP 始终自动下发当前 LAN 地址，改主路由 IP 无需改 DNS。"))
s.addremove = false
s.anonymous = true

o = s:option(Value, "image_name", translate("Docker 镜像") .. "<b>*</b>")
o.rmempty = false
o.datatype = "string"
o:value("adguard/adguardhome:latest", "adguard/adguardhome:latest")
o.default = "adguard/adguardhome:latest"

local blocks = agh_model.blocks()
local home = agh_model.home()

o = s:option(Value, "config_path", translate("配置目录") .. "<b>*</b>")
o.rmempty = false
o.datatype = "string"
o.description = translate("容器 work / conf 数据的持久化根目录，建议选择空间较大的挂载磁盘。")
local paths, default_path = agh_model.find_paths(blocks, home, "Configs")
for _, val in pairs(paths) do
    o:value(val, val)
end
o.default = default_path

o = s:option(Value, "web_port", translate("管理页面端口"))
o.rmempty = false
o.datatype = "port"
o.default = "3000"

-- Single source of truth for every DNS port reference in the plugin.
o = s:option(Value, "dns_port", translate("DNS 监听端口") .. "<b>*</b>")
o.rmempty = false
o.default = "5335"
o.description = translate("默认 5335；请勿使用 53（dnsmasq 占用）和 5353（mDNS/avahi 保留）端口，以免冲突导致断网或过滤失效。")
o.validate = function(self, value, section)
    local n = tonumber(value)
    if not n or n < 1 or n > 65535 or n ~= math.floor(n) then
        return nil, translate("请输入 1-65535 之间的有效端口号")
    end
    if n == 53 or n == 5353 then
        return nil, translate("53 由 dnsmasq 占用，5353 是 mDNS(avahi) 保留端口，请改用其他端口（推荐 5335）")
    end
    return value
end

-- Where AdGuard Home sends local PTR (reverse) lookups.
o = s:option(Value, "ptr_upstream_port", translate("PTR 反向解析上游端口"))
o.rmempty = true
o.default = ""
o.description = translate("留空或填 auto：自动跟随 dnsmasq 的实际端口（默认 53，推荐，可正确反查局域网主机名）。填 dns：强制跟随上方「DNS 监听端口」（PTR 会指向 AGH 自身，可能形成查询回环，不建议）。也可直接填具体端口号。每次安装/升级都会重新写入 YAML 与 /control/dns_config。")
o.validate = function(self, value, section)
    if value == nil or value == "" or value == "auto" or value == "dns" or value == "follow" then
        return value or ""
    end
    local n = tonumber(value)
    if not n or n < 1 or n > 65535 or n ~= math.floor(n) then
        return nil, translate("请留空、填 auto、dns，或填 1-65535 的端口号")
    end
    return value
end

o = s:option(Value, "admin_user", translate("管理账号"))
o.rmempty = false
o.datatype = "string"
o.default = "admin"

o = s:option(Value, "admin_pass", translate("管理密码"))
o.rmempty = false
o.password = true
o.datatype = "string"
o.default = "Adg20261201"
o.description = translate("首次安装时写入 AdGuard Home；之后可随时在此更改，点「升级/应用」即同步生效，新密码用于登录 :3000 管理页（至少 8 个字符）。")
o.validate = function(self, value, section)
    if not value or #value < 8 then
        return nil, translate("管理密码至少 8 个字符（AdGuard Home 要求）")
    end
    return value
end

o = s:option(Value, "update_interval", translate("订阅源自动更新间隔"))
o.rmempty = false
o.datatype = "uinteger"
o:value("12", "12 " .. translate("小时"))
o:value("24", "24 " .. translate("小时"))
o:value("48", "48 " .. translate("小时"))
o.default = "24"

return m
