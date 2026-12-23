local ButtonDialog = require("ui/widget/buttondialog")
local CheckButton = require("ui/widget/checkbutton")
local InputDialog = require("ui/widget/inputdialog")
local UIManager = require("ui/uimanager")
local Screen = require("device").screen
local JSON = require("json")
local random = require("random")
local util = require("util")
local BackgroundTask = require("ui.backgroundtask")
local Connection = require("ui.connection")
local Diagnostics = require("ui.diagnostics")
local ErrorFixes = require("ui.errorfixes")
local SecondTap = require("ui.secondtap")
local KindleFetchSettings = require("settings.settings")
local HttpUtil = require("util.httputil")
local LogUtil = require("util.logutil")
local NotifyUtil = require("util.notifyutil")
local StringUtil = require("util.stringutil")
local T = require("ffi/util").template
local _ = require("gettext")

-- reporting a problem or suggesting a feature, which is filed as an issue on GitHub, without needing an account there
local Feedback = {}

-- where it's sent, which files it (see feedback-worker)
Feedback.URL = "https://kindlefetch-feedback.william-spongberg.workers.dev"

-- how much is sent with it at most, in bytes, which the longest logs are over
local MAX_DETAILS = 38000
-- how many of the latest errors go with a problem, and how many letters of each
local MAX_ERRORS = 10
local MAX_ERROR_WIDTH = 1000

Feedback.PROBLEM = {
    id = "problem",
    name = _("Report a problem"),
    hint = _("What went wrong, and what were you doing?"),
    description = _(
        "It's posted on GitHub without your name, for anyone to read, with your device, versions and the latest errors."
    ),
    with_errors = true,
}
Feedback.IDEA = {
    id = "idea",
    name = _("Suggest a feature"),
    hint = _("What should Kindle Fetch do?"),
    description = _("It's posted on GitHub without your name, for anyone to read, with your device and versions."),
}

-- text without the name of whoever uses this computer, which the path of their own folder has in it
local function withoutHome(text)
    local home = os.getenv("HOME") or ""
    return #home > 1 and (text:gsub(home:gsub("%W", "%%%0"), "~")) or text
end

-- the latest errors, oldest first, each once however often it was logged, and without what's in quotes, which are the
-- names of books and what was searched for
local function latestErrors()
    local errors, seen = {}, {}
    local log = Diagnostics.recentLog()
    for i = #log, 1, -1 do
        local level, message = log[i]:match("^%S+ (%u+) (.*)$")
        if #errors < MAX_ERRORS and (level == "WARN" or level == "ERROR") then
            -- (the same but for how long it took, or how far it got)
            local same = message:gsub("%d+", "")
            if not seen[same] then
                seen[same] = true
                local line = log[i]:gsub('\\"', "'"):gsub('"[^"]*"', '"…"')
                table.insert(errors, 1, StringUtil.shorten(StringUtil.collapseWhitespace(line), MAX_ERROR_WIDTH))
            end
        end
    end
    return errors
end

-- what's sent with a kind of feedback: the versions, and for a problem the latest errors, or with_log, the diagnostics
local function details(kind, with_log)
    if not kind.with_errors then
        return Diagnostics.summary()
    elseif not with_log then
        return withoutHome(Diagnostics.summary() .. "\n" .. table.concat(latestErrors(), "\n"))
    end
    local report = withoutHome(Diagnostics.report())
    if #report > MAX_DETAILS then
        -- (leaving out the oldest of the log, which is at its end)
        local start = math.floor(MAX_DETAILS / 4)
        report = report:sub(1, start) .. "\n…\n" .. report:sub(start - MAX_DETAILS)
    end
    return util.fixUtf8(report, "?")
end

-- say why a kind's feedback couldn't be sent, going by the answer to it and what went wrong
local function sayUnsent(kind, answer, err)
    if answer.error == "address limit" then
        local hours = math.max(1, math.ceil((tonumber(answer.wait) or 0) / 3600))
        NotifyUtil.message(
            T(
                StringUtil.plural(
                    _("You can send 3 reports a day. What you typed is saved, so you can send it in %1 hour."),
                    _("You can send 3 reports a day. What you typed is saved, so you can send it in %1 hours."),
                    hours
                ),
                hours
            )
        )
        return
    elseif answer.error == "daily limit" then
        NotifyUtil.message(
            _("There's been a lot of feedback today. What you typed is saved, so you can send it tomorrow.")
        )
        return
    end
    ErrorFixes.show(
        T(_("Your feedback couldn't be sent: %1"), err or _("it isn't being taken right now")),
        err,
        function()
            Feedback.send(kind)
        end
    )
end

-- send what was typed of a kind, turning Wi-Fi on if need be, then say which issue it is
function Feedback.send(kind)
    local draft = KindleFetchSettings:getUnsentFeedback(kind.id)
    Connection.run(function()
        BackgroundTask.withMessage("sending feedback", _("Sending your feedback..."), function()
            return HttpUtil.getBody(Feedback.URL, {
                form = {
                    -- (for one sent again, as its answer didn't arrive, not to be taken for another)
                    { "id", draft.id },
                    { "kind", kind.id },
                    { "text", draft.text },
                    { "details", details(kind, draft.with_log) },
                },
            })
        end, function(body, err)
            if err == HttpUtil.CANCELLED then
                Feedback.write(kind)
                return
            end
            local ok, answer = pcall(JSON.decode, body or "")
            answer = ok and type(answer) == "table" and answer or {}
            local number = tonumber(answer.number)
            if not number then
                LogUtil.warn("feedback wasn't taken:", tostring(answer.error or err or "it wasn't an answer to it"))
                sayUnsent(kind, answer, err)
                return
            end
            LogUtil.info("sent feedback, which is issue", number)
            KindleFetchSettings:setUnsentFeedback(kind.id, nil)
            NotifyUtil.message(T(_("Thank you! It's issue #%1 on Kindle Fetch's GitHub page."), number))
        end)
    end)
end

-- type a kind of feedback in, and send it
function Feedback.write(kind)
    local draft = KindleFetchSettings:getUnsentFeedback(kind.id) or { text = "" }
    local wide = Screen:getWidth() > Screen:getHeight()
    local dialog, log_box
    -- save what's been typed until it's sent, as one that's new where it isn't what was typed before
    local function keep()
        -- (closed first, as a Chinese keyboard keeps its suggestions in the box until then)
        dialog:onCloseKeyboard()
        local text = StringUtil.trim(dialog:getInputText())
        local with_log = log_box and log_box.checked or nil
        if text == draft.text and with_log == draft.with_log then
            return
        end
        local id = text == draft.text and draft.id or random.uuid():lower()
        KindleFetchSettings:setUnsentFeedback(
            kind.id,
            text ~= "" and { text = text, id = id, with_log = with_log } or nil
        )
    end
    dialog = InputDialog:new {
        title = kind.name,
        description = kind.description,
        input = draft.text,
        input_hint = kind.hint,
        allow_newline = true,
        -- (on a wide screen, for its buttons to fit above the keyboard)
        width = wide and math.floor(Screen:getWidth() * 0.9) or nil,
        text_height = Screen:scaleBySize(wide and 45 or 90),
        buttons = {
            {
                {
                    text = _("Cancel"),
                    id = "close",
                    callback = function()
                        keep()
                        UIManager:close(dialog)
                    end,
                },
                {
                    text = _("Send"),
                    callback = function()
                        if StringUtil.trim(dialog:getInputText()) == "" then
                            NotifyUtil.info(kind.hint)
                            return
                        end
                        keep()
                        UIManager:close(dialog)
                        Feedback.send(kind)
                    end,
                },
            },
        },
    }
    if kind.with_errors then
        log_box = CheckButton:new {
            text = _("Include settings and log (names books you looked for)"),
            checked = draft.with_log,
            parent = dialog,
        }
        dialog:addWidget(log_box)
    end
    SecondTap.show(dialog)
    dialog:onShowKeyboard()
end

-- ask which kind it is
function Feedback.choose()
    local dialog
    local function button(kind)
        return {
            {
                text = kind.name,
                callback = function()
                    UIManager:close(dialog)
                    Feedback.write(kind)
                end,
            },
        }
    end
    dialog = ButtonDialog:new {
        title = _("Send feedback"),
        title_align = "center",
        buttons = { button(Feedback.PROBLEM), button(Feedback.IDEA) },
    }
    SecondTap.show(dialog)
end

return Feedback
