local WidgetContainer = require("ui/widget/container/widgetcontainer")
local UIManager = require("ui/uimanager")
local ConfirmBox = require("ui/widget/confirmbox")
local InfoMessage = require("ui/widget/infomessage")
local DataStorage = require("datastorage")
local LuaSettings = require("luasettings")
local Rollback = require("updater.rollback")
local T = require("ffi/util").template
local _ = require("gettext")

-- what's left when Kindle Fetch can't load or start (see main.lua), using only KOReader, as its modules may not work
local SafeMode = {}

-- where the plugin is, from where this file was loaded, rather than asking PathUtil, which may be what doesn't work
local PLUGIN_PATH = debug.getinfo(1, "S").source:match("^@(.+)/safemode%.lua$")

local function askForRestart(version)
    UIManager:askForRestart(
        T(_("Kindle Fetch has gone back to v%1, which KOReader will use once it restarts."), version)
    )
end

-- save that a version isn't to be offered again every day, straight to Kindle Fetch's settings, whose own code may fail
local function skipVersion(version)
    pcall(function()
        local settings_file = LuaSettings:open(DataStorage:getSettingsDir() .. "/kindlefetch_settings.lua")
        settings_file:saveSetting("skipped_version", version)
        settings_file:flush()
    end)
end

-- swap back to the version before, once confirmed, then offer to restart KOReader, which loads it as it starts
local function goBack()
    -- rather than swapping them again, which would put back the version that can't start
    local gone_back_to = Rollback.goneBackTo(PLUGIN_PATH)
    if gone_back_to then
        askForRestart(gone_back_to)
        return
    end

    local previous_version = Rollback.previousVersion(PLUGIN_PATH) or "?"
    UIManager:show(ConfirmBox:new {
        text = T(_("Go back to Kindle Fetch v%1?"), previous_version),
        ok_text = _("Go back"),
        ok_callback = function()
            local broken_version = Rollback.installedVersion(PLUGIN_PATH)
            local ok, err = Rollback.goBack(PLUGIN_PATH)
            if not ok then
                UIManager:show(InfoMessage:new {
                    text = T(_("Going back failed: %1"), err),
                    icon = "notice-warning",
                })
                return
            end
            skipVersion(broken_version)
            askForRestart(previous_version)
        end,
    })
end

-- Kindle Fetch's menu, with only what's left, for the error it couldn't start with
function SafeMode.addToMainMenu(menu_items, err)
    local previous_version = PLUGIN_PATH and (Rollback.goneBackTo(PLUGIN_PATH) or Rollback.previousVersion(PLUGIN_PATH))
    -- the error, without where it happened, which is in crash.log
    local reason = tostring(err):match("^[^\n]*")
    menu_items.kindlefetch = {
        text = _("Kindle Fetch"),
        sorting_hint = "search",
        sub_item_table = {
            {
                text = _("Kindle Fetch couldn't start"),
                callback = function()
                    UIManager:show(InfoMessage:new {
                        text = T(_("Kindle Fetch couldn't start: %1\n\nSee crash.log for where."), reason),
                        icon = "notice-warning",
                    })
                end,
            },
            {
                text = previous_version and T(_("Go back to v%1"), previous_version)
                    or _("Go back to the version before"),
                -- one is only kept once Kindle Fetch has updated itself
                enabled = previous_version ~= nil,
                callback = goBack,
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
