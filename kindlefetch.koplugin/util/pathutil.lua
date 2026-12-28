local lfs = require("libs/libkoreader-lfs")
local DataStorage = require("datastorage")

local PathUtil = {}

local DATA_DIR = DataStorage:getDataDir()
-- plugins can live in several places, so the plugin root is worked out from where this file was loaded
local PLUGIN_PATH = debug.getinfo(1, "S").source:match("^@(.+)/util/pathutil%.lua$")
    or DATA_DIR .. "/plugins/kindlefetch.koplugin"

function PathUtil.getPluginPath()
    return PLUGIN_PATH
end

-- scratch directory for downloads, removed after a plugin update so it must only ever hold our own files
function PathUtil.getTmpPath()
    local cache_path = DATA_DIR .. "/cache"
    local tmp_path = cache_path .. "/kindlefetch"
    lfs.mkdir(cache_path)
    lfs.mkdir(tmp_path)
    return tmp_path
end

return PathUtil
