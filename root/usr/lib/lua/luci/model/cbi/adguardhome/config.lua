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

-- Setup section: parameters only take effect on install / upgrade
s = m:section(TypedSection, "adguardhome", translate("安装配置"),
    translate("以下参数仅在首次安装或升级时生效，修改后请点击「升级/应用」。"))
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

o = s:option(Value, "dns_port", translate("DNS 监听端口"))
o.rmempty = false
o.datatype = "port"
o.default = "53"

o = s:option(Value, "admin_user", translate("管理账号"))
o.rmempty = false
o.datatype = "string"
o.default = "admin"

o = s:option(Value, "admin_pass", translate("管理密码"))
o.rmempty = false
o.password = true
o.datatype = "string"
o.default = "Adg20261201"
o.description = translate("首次安装时写入 AdGuard Home；升级不会重置已设置的密码。")

o = s:option(Value, "update_interval", translate("订阅源自动更新间隔"))
o.rmempty = false
o.datatype = "uinteger"
o:value("12", "12 " .. translate("小时"))
o:value("24", "24 " .. translate("小时"))
o:value("48", "48 " .. translate("小时"))
o.default = "24"

return m
