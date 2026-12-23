local helper = require("helper")

describe("Feedback", function()
    local Feedback, Settings, LogUtil
    -- what the Worker answers with, as getBody returns it, and the forms posted to it, by their fields' names
    local answer, posted

    before_each(function()
        helper.reset()
        helper.state.data_dir = helper.tmpdir("data")
        helper.run("mkdir -p " .. helper.quote(helper.state.data_dir .. "/settings"))
        helper.state.env.HOME = "/home/reader"
        answer, posted = { '{"number":12}', nil, 200 }, {}
        local HttpUtil = require("util.httputil")
        HttpUtil.canCancel = function()
            return true
        end
        HttpUtil.getBody = function(url, opts)
            assert.are.equal(require("ui.feedback").URL, url)
            local form = {}
            for _, field in ipairs(opts.form) do
                form[field[1]] = field[2]
            end
            table.insert(posted, form)
            return answer[1], answer[2], answer[3]
        end
        Settings = require("settings.settings")
        Settings:load()
        LogUtil = require("util.logutil")
        Feedback = require("ui.feedback")
    end)

    after_each(helper.cleanup)

    local function press(dialog, text)
        for _, row in ipairs(dialog.buttons or dialog.other_buttons) do
            for _, button in ipairs(row) do
                if button.text == text then
                    button.callback()
                    return helper.lastShown()
                end
            end
        end
        error("no button " .. text)
    end

    -- open the box for a kind from the menu, by what its button says, and type text in it
    local function write(name, text)
        Feedback.choose()
        local dialog = press(helper.lastShown(), name)
        assert.are.equal(name, dialog.title)
        if text then
            dialog:setInputText(text)
        end
        return dialog
    end

    it("sends a problem with the versions and the latest errors, then says which issue it is", function()
        LogUtil.info("found 5 books")
        LogUtil.warn("could not fetch from libgen.vg")
        LogUtil.err("reading /home/reader/books went wrong")
        press(write("Report a problem", " It broke\nwhen I searched "), "Send")

        assert.are.equal(1, #posted)
        assert.are.equal("problem", posted[1].kind)
        assert.are.equal("It broke\nwhen I searched", posted[1].text)
        assert.matches("^%x+$", posted[1].id)
        assert.are.equal(32, #posted[1].id)
        assert.matches(
            "^Kindle Fetch [^\n]*\n%d%d:%d%d:%d%d WARN could not fetch from libgen.vg\n"
                .. "%d%d:%d%d:%d%d ERROR reading ~/books went wrong$",
            posted[1].details
        )
        assert.are.equal("Thank you! It's issue #12 on Kindle Fetch's GitHub page.", helper.lastShown().text)
    end)

    it("sends an idea with only the versions", function()
        LogUtil.err("something broke")
        press(write("Suggest a feature", "Audiobooks"), "Send")
        assert.are.equal("idea", posted[1].kind)
        assert.are.equal(require("ui.diagnostics").summary(), posted[1].details)
    end)

    -- as anyone can read it
    it("leaves the names of books and searches out of the errors", function()
        LogUtil.warn(string.format("download of %q failed: timed out", 'The "Best" of Poe'))
        press(write("Report a problem", "It broke"), "Send")
        assert.matches('WARN download of "…" failed: timed out$', posted[1].details)
        assert.is_nil(posted[1].details:find("Poe", 1, true))
    end)

    it("has an error logged again and again once, and only the latest ten", function()
        for i = 1, 12 do
            LogUtil.warn("problem " .. ("x"):rep(i))
        end
        for i = 1, 5 do
            LogUtil.warn(string.format("failed after %ds", i))
        end
        press(write("Report a problem", "It broke"), "Send")
        local _, count = posted[1].details:gsub("WARN", "")
        assert.are.equal(10, count)
        assert.matches("WARN problem xxxx\n", posted[1].details)
        assert.is_nil(posted[1].details:find("WARN problem xxx\n"))
        assert.matches("WARN failed after 5s$", posted[1].details)
    end)

    it("includes the log where that's ticked, the latest of one that's too long", function()
        for i = 1, 200 do
            LogUtil.info(string.format("found %q", "Dune " .. i .. ("é"):rep(200)))
        end
        local dialog = write("Report a problem", "It broke")
        dialog.added_widget.checked = true
        press(dialog, "Send")
        assert.matches("\nLanguages: en\n", posted[1].details, 1, true)
        assert.is_nil(posted[1].details:find("Dune 1é", 1, true))
        assert.matches("Dune 200é", posted[1].details, 1, true)
        assert.is_true(#posted[1].details < 40000)
    end)

    it("asks for something to be typed", function()
        local dialog = write("Report a problem", " \n")
        press(dialog, "Send")
        assert.are.same({}, posted)
        assert.is_false(helper.wasClosed(dialog))
        assert.are.equal("What went wrong, and what were you doing?", helper.lastNotification())
    end)

    it("keeps what was typed when it's closed, until it's sent", function()
        press(write("Report a problem", "It broke"), "Cancel")
        assert.are.equal("", write("Suggest a feature").input)
        local dialog = write("Report a problem")
        assert.are.equal("It broke", dialog.input)
        press(dialog, "Send")
        assert.are.equal("", write("Report a problem").input)
    end)

    it("still has what was typed once KOReader is restarted, until it's sent", function()
        local function restart()
            package.loaded["settings.settings"] = nil
            package.loaded["ui.feedback"] = nil
            Feedback = require("ui.feedback")
        end
        answer = { '{"error":"address limit","wait":7201}', nil, 429 }
        local dialog = write("Report a problem", 'It "broke"\nwhen I searched')
        dialog.added_widget.checked = true
        press(dialog, "Send")
        press(write("Suggest a feature", "Audiobooks"), "Cancel")

        restart()
        assert.are.equal("Audiobooks", write("Suggest a feature").input)
        dialog = write("Report a problem")
        assert.are.equal('It "broke"\nwhen I searched', dialog.input)
        assert.is_true(dialog.added_widget.checked)
        answer = { '{"number":12}', nil, 200 }
        press(dialog, "Send")
        assert.are.equal(posted[1].id, posted[2].id)

        restart()
        assert.are.equal("", write("Report a problem").input)
        press(write("Suggest a feature", " "), "Cancel")
        restart()
        assert.are.equal("", write("Suggest a feature").input)
    end)

    it("starts afresh where what was saved can't be read", function()
        for _, saved in ipairs({
            3,
            { problem = "It broke" },
            { problem = { text = 5, id = "a" } },
            { problem = { text = "a" } },
        }) do
            Settings:setSetting("unsent_feedback", saved)
            assert.are.equal("", write("Report a problem").input)
        end
    end)

    it("sends the same one again where it couldn't be, but another once it's changed", function()
        answer = { nil, "operation timed out" }
        local message = press(write("Report a problem", "It broke"), "Send")
        assert.are.equal("Your feedback couldn't be sent: operation timed out", message.text)
        message = press(message, "Try again")
        assert.are.equal(posted[1].id, posted[2].id)
        assert.are.equal("Your feedback couldn't be sent: operation timed out", message.text)

        press(write("Report a problem", "It broke again"), "Send")
        assert.are_not.equal(posted[1].id, posted[3].id)
    end)

    it("says so where it isn't taken, whatever the answer", function()
        for _, body in ipairs({ '{"error":"GitHub didn\'t take it"}', "<html>", "[]", "3", '{"number":"no"}' }) do
            answer = { body, nil, 502 }
            local message = press(write("Report a problem", "It broke"), "Send")
            assert.are.equal("Your feedback couldn't be sent: it isn't being taken right now", message.text)
        end
    end)

    it("says when the next can be sent, keeping this one, once there have been too many", function()
        answer = { '{"error":"address limit","wait":7201}', nil, 429 }
        assert.are.equal(
            "You can send 3 reports a day. What you typed is saved, so you can send it in 3 hours.",
            press(write("Report a problem", "It broke"), "Send").text
        )
        answer = { '{"error":"address limit","wait":5}', nil, 429 }
        assert.matches("send it in 1 hour%.$", press(write("Report a problem"), "Send").text)
        answer = { '{"error":"daily limit","wait":5}', nil, 429 }
        assert.matches("saved, so you can send it tomorrow%.$", press(write("Report a problem"), "Send").text)
        assert.are.equal("It broke", write("Report a problem").input)
    end)

    it("goes back to what was typed once sending is called off", function()
        answer = { nil, require("util.httputil").CANCELLED }
        local dialog = press(write("Report a problem", "It broke"), "Send")
        assert.are.equal("Report a problem", dialog.title)
        assert.are.equal("It broke", dialog.input)
    end)

    -- which only whoever makes Kindle Fetch can fix
    it("is offered where something goes wrong in Kindle Fetch itself", function()
        require("util.guard").call("testing", function()
            error("a mistake")
        end)
        local message = helper.lastShown()
        assert.are.equal("Kindle Fetch: something went wrong, see crash.log", message.text)
        press(press(message, "Report it"), "Send")
        assert.are.same({}, posted)

        local dialog = helper.lastShown()
        dialog:setInputText("It broke")
        press(dialog, "Send")
        assert.matches("ERROR testing went wrong: [^\n]*a mistake", posted[1].details)
    end)
end)
