local NetworkMgr = require("ui/network/manager")
local SecondTap = require("ui.secondtap")
local Connection = require("ui.connection")
local BackgroundTask = require("ui.backgroundtask")
local ConfirmBox = require("ui/widget/confirmbox")
local KindleFetchSettings = require("settings.settings")
local SettingsPage = require("settings.settingspage")
local ZlibLogin = require("ui.zliblogin")
local ZlibAccount = require("api.zlibaccount")
local CurlUpdater = require("updater.curlupdater")
local PluginUpdater = require("updater.pluginupdater")
local CurlUtil = require("util.curlutil")
local CurlVersion = require("util.curlversion")
local HttpUtil = require("util.httputil")
local LogUtil = require("util.logutil")
local NotifyUtil = require("util.notifyutil")
local Errors = require("util.errors")
local Guard = require("util.guard")
local _ = require("gettext")

-- the buttons offered with an error for what fixes it (see Errors.fixOf), most then calling retry where given
local ErrorFixes = {}

-- turn encrypted DNS on or off, then retry where given
local function setEncryptedDns(on, retry)
    local ok, err = KindleFetchSettings:setEncryptedDns(on)
    if not ok then
        NotifyUtil.error(err)
        return
    end
    LogUtil.info("turned encrypted DNS", on and "on" or "off", "as the network couldn't find the sites")
    if retry then
        retry()
    end
end

-- turn encrypted DNS on, then retry, unless the network blocks that too, as then no site could be found at all
local function tryEncryptedDns(retry)
    BackgroundTask.withMessage("trying encrypted DNS", _("Trying encrypted DNS..."), function()
        return HttpUtil.getBody(CurlUtil.DOH_URL)
    end, function(body, err, status)
        if body or status then
            setEncryptedDns(true, retry)
        elseif err ~= HttpUtil.CANCELLED then
            LogUtil.warn("not turning encrypted DNS on, as it can't be reached:", err)
            NotifyUtil.error(_("Encrypted DNS can't be reached on this network either, so try another Wi-Fi network"))
        end
    end)
end

local function button(text, callback)
    return { text = text, callback = callback }
end

-- the button to turn it off, where it's on, as a network that blocks it has no site be found
local function turnOffEncryptedDns(retry)
    return button(_("Turn off encrypted DNS"), function()
        setEncryptedDns(false, retry)
    end)
end

-- each kind of fix, as the button that fixes it, or nil where it can't here and now
ErrorFixes.FIXES = {
    log_in = function(retry)
        -- as with the next of several books that failed for it
        if ZlibAccount:isLoggedIn() then
            return nil
        end
        return button(_("Log in"), function()
            ZlibLogin.show(retry)
        end)
    end,
    update_curl = function()
        return button(_("Update curl"), function()
            CurlUpdater.checkVersion(true)
        end)
    end,
    -- as the network's own DNS may be what's blocking the sites (#55)
    encrypted_dns = function(retry)
        if not CurlVersion.canUseEncryptedDns() then
            -- (which a Kindle's can once it's updated)
            return CurlVersion.isOutdated() and ErrorFixes.FIXES.update_curl() or nil
        elseif KindleFetchSettings:getEncryptedDns() then
            return turnOffEncryptedDns(retry)
        end
        return button(_("Use encrypted DNS"), function()
            tryEncryptedDns(retry)
        end)
    end,
    proxy = function()
        return button(_("HTTP Proxy…"), function()
            SettingsPage:changeProxy()
        end)
    end,
    -- as when a site's pages have changed
    check_updates = function()
        return button(_("Check for updates"), function()
            Connection.run(function()
                NotifyUtil.info(_("Checking for updates..."))
                PluginUpdater.checkForUpdates(true)
            end)
        end)
    end,
    libraries = function()
        return button(_("Your Libraries…"), function()
            SettingsPage:changeLibraries()
        end)
    end,
    try_again = function(retry)
        return retry and button(_("Try again"), retry)
    end,
    -- a mistake in Kindle Fetch, which its maker can only fix once told of it
    report = function()
        return button(_("Report it"), function()
            -- (which says what goes wrong with these)
            local Feedback = require("ui.feedback")
            Feedback.write(Feedback.PROBLEM)
        end)
    end,
    -- not even trying again (see buttons)
    nothing = function() end,
    -- with Wi-Fi on, trying again, as the internet may only have dropped
    connect = function(retry)
        if not retry or NetworkMgr:isWifiOn() then
            return ErrorFixes.FIXES.try_again(retry)
        end
        -- (whatever KOReader is set to do where Wi-Fi is needed, as it has been asked for)
        return button(_("Turn on Wi-Fi"), function()
            NetworkMgr:turnOnWifiAndWaitForConnection(retry)
        end)
    end,
}

-- the button for what fixes err, or nil where nothing does here and now
function ErrorFixes.fix(err, retry)
    local fix = ErrorFixes.FIXES[Errors.fixOf(err)]
    return fix and fix(retry)
end

-- the kinds of fix with trying again beside them, as it may have passed, or been fixed already
local OR_TRY_AGAIN = { encrypted_dns = true, libraries = true, proxy = true, check_updates = true, report = true }

-- a row of buttons for what fixes err, or for trying again, where it can be, as what went wrong may have passed
function ErrorFixes.buttons(err, retry)
    local kind = Errors.fixOf(err)
    if kind == "nothing" then
        return {}
    end
    local buttons = { ErrorFixes.fix(err, retry) }
    if #buttons == 0 or OR_TRY_AGAIN[kind] then
        table.insert(buttons, ErrorFixes.FIXES.try_again(retry))
    elseif kind == "connect" and NetworkMgr:isWifiOn() and KindleFetchSettings:getEncryptedDns() then
        table.insert(buttons, turnOffEncryptedDns(retry))
    end
    return buttons
end

-- say text with what fixes err (see buttons) and other_rows, in a message that stays, or else as an error
function ErrorFixes.show(text, err, retry, other_rows)
    local rows = {}
    for __, row in ipairs({ ErrorFixes.buttons(err, retry), unpack(other_rows or {}) }) do
        if #row > 0 then
            table.insert(rows, row)
        end
    end
    if #rows == 0 then
        NotifyUtil.error(text)
        return
    end
    -- (a second tap on which could land beside the search box, closing it)
    SecondTap.show(ConfirmBox:new {
        text = text,
        icon = "notice-warning",
        no_ok_button = true,
        cancel_text = _("Close"),
        other_buttons = rows,
        -- (what can be done about it, before closing it)
        other_buttons_first = true,
    })
end

-- (offering to report it)
Guard.show = ErrorFixes.show

return ErrorFixes
