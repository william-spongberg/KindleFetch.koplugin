local WidgetContainer = require("ui/widget/container/widgetcontainer")
local UIManager = require("ui/uimanager")
local ConfirmBox = require("ui/widget/confirmbox")
local InfoMessage = require("ui/widget/infomessage")
local NetworkMgr = require("ui/network/manager")
local logger = require("logger")
local T = require("ffi/util").template
local _ = require("gettext")

-- what's left when Kindle Fetch can't load or start (see main.lua), using only KOReader, as its modules may not work
local SafeMode = {}

local RELEASES_URL = "github.com/william-spongberg/KindleFetch.koplugin/releases"

local function warn(text)
    UIManager:show(InfoMessage:new {
        text = text,
        icon = "notice-warning",
    })
end

-- say why another version can't be installed from here, and where to get one
local function sayCopyOver(why)
    warn(
        T(_("Kindle Fetch can't install another version: %1\n\nCopy one over USB instead, from %2"), why, RELEASES_URL)
    )
end

-- install the latest version, without Kindle Fetch's own updater, which doesn't work either
local function installLatest()
    local ok, err = xpcall(function()
        require("updater.rescue").install(sayCopyOver)
    end, debug.traceback)
    if not ok then
        logger.err("KindleFetch:", "could not install the latest version:", err)
        sayCopyOver(_("see crash.log for why"))
    end
end

-- install another version, with Kindle Fetch's own updater, unless that's what doesn't work
local function chooseVersion()
    local ok, err = xpcall(function()
        require("updater.pluginupdater").chooseVersion()
    end, debug.traceback)
    if not ok then
        logger.err("KindleFetch:", "could not list the versions to choose from:", err)
        UIManager:show(ConfirmBox:new {
            text = _(
                "The versions to choose from can't be listed. Install the latest version of Kindle Fetch instead?"
            ),
            ok_text = _("Install"),
            ok_callback = function()
                NetworkMgr:runWhenConnected(installLatest)
            end,
        })
    end
end

-- Kindle Fetch's menu, with only what's left, for the error it couldn't start with
function SafeMode.addToMainMenu(menu_items, err)
    -- the error, without where it happened, which is in crash.log
    local reason = tostring(err):match("^[^\n]*")
    menu_items.kindlefetch = {
        text = _("Kindle Fetch"),
        sorting_hint = "search",
        sub_item_table = {
            {
                text = _("Kindle Fetch couldn't start"),
                callback = function()
                    warn(T(_("Kindle Fetch couldn't start: %1\n\nSee crash.log for where."), reason))
                end,
            },
            {
                text = _("Choose another version"),
                callback = chooseVersion,
            },
        },
    }
end

-- Kindle Fetch, when it couldn't be loaded, as a plugin with only that menu
function SafeMode.new(err)
    local Plugin = WidgetContainer:extend {
        name = "kindlefetch",
        is_doc_only = false,
    }
    function Plugin:init()
        self.ui.menu:registerToMainMenu(self)
    end
    function Plugin:addToMainMenu(menu_items)
        SafeMode.addToMainMenu(menu_items, err)
    end
    return Plugin
end

-- show that menu instead when it couldn't start, registering again in case it failed first, at worst adding it twice
function SafeMode.takeOver(plugin, err)
    plugin.addToMainMenu = function(__, menu_items)
        SafeMode.addToMainMenu(menu_items, err)
    end
    if plugin.ui and plugin.ui.menu then
        plugin.ui.menu:registerToMainMenu(plugin)
    end
end

return SafeMode
