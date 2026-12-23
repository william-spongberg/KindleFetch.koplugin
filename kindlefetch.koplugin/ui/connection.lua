local NetworkMgr = require("ui/network/manager")
local ConfirmBox = require("ui/widget/confirmbox")
local SecondTap = require("ui.secondtap")
local _ = require("gettext")

-- doing what needs a connection once there's one
local Connection = {}

-- turn Wi-Fi on, then call fn, whatever KOReader is set to do where it's needed, as it has been asked for
function Connection.turnOn(fn)
    NetworkMgr:turnOnWifiAndWaitForConnection(fn)
end

-- whether KOReader is set to do nothing about there being none, when it waits a while without a word, then gives up
function Connection.isIgnored()
    return not NetworkMgr:isConnected() and G_reader_settings:readSetting("wifi_enable_action") == "ignore"
end

-- call fn once connected, turning Wi-Fi on first as KOReader is set to, or where it's set to ignore that, offering to
function Connection.run(fn)
    if not Connection.isIgnored() then
        NetworkMgr:runWhenConnected(fn)
        return
    end
    SecondTap.show(ConfirmBox:new {
        text = _("There's no internet connection."),
        icon = "notice-warning",
        cancel_text = _("Close"),
        ok_text = NetworkMgr:isWifiOn() and _("Try again") or _("Turn on Wi-Fi"),
        ok_callback = function()
            Connection.turnOn(fn)
        end,
    })
end

return Connection
