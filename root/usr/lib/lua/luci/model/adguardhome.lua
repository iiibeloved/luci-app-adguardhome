-- Model helper for AdGuard Home config path discovery (modelled on luci.model.homeassistant)
local util  = require "luci.util"
local jsonc = require "luci.jsonc"

local agh = {}

-- List mountpoints of block devices with filesystem size > 1G
agh.blocks = function()
    local f = io.popen("lsblk -s -f -b -o NAME,FSSIZE,MOUNTPOINT --json", "r")
    local vals = {}
    if f then
        local ret = f:read("*all")
        f:close()
        local ok, obj = pcall(jsonc.parse, ret)
        if ok and obj and obj["blockdevices"] then
            for _, val in pairs(obj["blockdevices"]) do
                local fsize = val["fssize"]
                if fsize ~= nil and string.len(fsize) > 10 and val["mountpoint"] then
                    vals[#vals + 1] = val["mountpoint"]
                end
            end
        end
    end
    return vals
end

-- Resolve the storage home directories from iStoreOS quickstart settings
agh.home = function()
    local uci = require "luci.model.uci".cursor()
    local home_dirs = {}
    home_dirs["main_dir"] = uci:get_first("quickstart", "main", "main_dir", "/root")
    home_dirs["Configs"] = uci:get_first("quickstart", "main", "conf_dir", home_dirs["main_dir"] .. "/Configs")
    home_dirs["Public"] = uci:get_first("quickstart", "main", "pub_dir", home_dirs["main_dir"] .. "/Public")
    home_dirs["Downloads"] = uci:get_first("quickstart", "main", "dl_dir", home_dirs["Public"] .. "/Downloads")
    home_dirs["Caches"] = uci:get_first("quickstart", "main", "tmp_dir", home_dirs["main_dir"] .. "/Caches")
    return home_dirs
end

-- Build candidate config paths (<mount>/Configs/AdGuardHome) and pick a default
agh.find_paths = function(blocks, home_dirs, path_name)
    local configs = {}
    local default_path = home_dirs[path_name] .. "/AdGuardHome"

    if #blocks == 0 then
        table.insert(configs, default_path)
    else
        for _, val in pairs(blocks) do
            table.insert(configs, val .. "/" .. path_name .. "/AdGuardHome")
        end
        local without_conf_dir = "/root/" .. path_name .. "/AdGuardHome"
        if default_path == without_conf_dir then
            default_path = configs[1]
        end
    end

    return configs, default_path
end

return agh
