local MultiInputDialog = require("ui/widget/multiinputdialog")
local UIManager = require("ui/uimanager")
local Dialogs = require("ui.dialogs")
local Connection = require("ui.connection")
local HttpUtil = require("util.httputil")
local LogUtil = require("util.logutil")
local NotifyUtil = require("util.notifyutil")
local StringUtil = require("util.stringutil")
local BackgroundTask = require("ui.backgroundtask")
local ZlibAccount = require("api.zlibaccount")
local Errors = require("util.errors")
local Guard = require("util.guard")
local T = require("ffi/util").template
local _ = require("gettext")

local ZlibLogin = {}

-- the email last typed in, to only have the password to type again after one that didn't work
local last_email

-- log in, turning wifi on if need be, saying so until Z-Library answers, with a Cancel, then calling on_logged_in
function ZlibLogin.login(email, password, on_logged_in)
    Connection.run(function()
        BackgroundTask.withMessage("logging in to Z-Library", _("Logging in to Z-Library..."), function()
            -- (nothing after a mistake, see Guard.call)
            return Guard.call("logging in to Z-Library", ZlibAccount.login, Guard.quiet, ZlibAccount, email, password)
        end, function(logged_in, err)
            if err == HttpUtil.CANCELLED then
                LogUtil.info("logging in to Z-Library was called off")
            elseif not logged_in then
                -- to put right what was typed
                NotifyUtil.error(T(_("Logging in to Z-Library failed: %1"), err or Errors.UNEXPECTED), function()
                    ZlibLogin.show(on_logged_in)
                end)
            else
                NotifyUtil.info(_("Logged in to Z-Library"))
                if on_logged_in then
                    on_logged_in()
                end
            end
        end)
    end)
end

-- ask for the email and password of the Z-Library account to log into, and log in (see login)
function ZlibLogin.show(on_logged_in)
    local known_email = last_email or ZlibAccount:getEmailToLogIn()
    local options = {
        title = _("Log in to Z-Library"),
        -- the password's, once the email is there
        focused_field_idx = known_email and 2 or 1,
        fields = {
            {
                text = known_email or "",
                hint = _("Email"),
            },
            {
                text = "",
                hint = _("Password"),
                text_type = "password",
            },
        },
    }
    Dialogs.showForm(MultiInputDialog, options, _("Log in"), function(form)
        local fields = form:getFields()
        local email, password = StringUtil.trim(fields[1]), fields[2]
        if email == "" or password == "" then
            NotifyUtil.info(_("Enter the email and password of your Z-Library account"))
            return
        end
        last_email = email
        UIManager:close(form)
        ZlibLogin.login(email, password, on_logged_in)
    end)
end

return ZlibLogin
