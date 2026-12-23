local helper = require("helper")

describe("ScreenSize", function()
    local ScreenSize, screen, turned

    before_each(function()
        helper.reset()
        turned = nil
        screen = require("device").screen
        ScreenSize = require("ui.screensize")
    end)

    after_each(helper.cleanup)

    local function resize(w, h)
        screen.getSize = function()
            return { w = w, h = h }
        end
        screen.getWidth = function()
            return w
        end
        screen.getHeight = function()
            return h
        end
    end

    -- a dialog in the middle of the screen, which closes with a tap anywhere on it
    local function dialogOn(w, h)
        resize(w, h)
        local dialog = {
            { dimen = screen:getSize() },
            ges_events = {
                Tap = { { range = { x = 0, y = 0, w = w, h = h } } },
                TapTitle = { { range = { x = 5, y = 5, w = 50, h = 20 } } },
                Swipe = { {} },
            },
        }
        ScreenSize.follow(dialog)
        return dialog
    end

    it("keeps a dialog in the middle of the screen as it turns, back and forth", function()
        local dialog = dialogOn(600, 800)
        for _, size in ipairs({ { w = 800, h = 600 }, { w = 600, h = 800 } }) do
            resize(size.w, size.h)
            dialog.onScreenResize(dialog)
            assert.are.same(size, dialog[1].dimen)
            local range = dialog.ges_events.Tap[1].range
            assert.are.same(size, { w = range.w, h = range.h })
            assert.are.equal(50, dialog.ges_events.TapTitle[1].range.w)
        end
    end)

    it("lays one with rows of buttons out again, no wider than the screen", function()
        resize(1600, 900)
        local dialog = require("ui/widget/buttondialog"):new { buttons = {}, width = 1000 }
        ScreenSize.follow(dialog)
        local width
        dialog.init = function(self)
            width = self.width
        end
        resize(600, 900)
        dialog:onScreenResize()
        assert.are.equal(540, width)
    end)

    it("leaves those that do so themselves alone", function()
        local own = { onScreenResize = "own" }
        local typing = { onShowKeyboard = function() end }
        ScreenSize.follow(own)
        ScreenSize.follow(typing)
        assert.are.equal("own", own.onScreenResize)
        assert.is_nil(typing.onScreenResize)
    end)

    describe("turnWith", function()
        local window, resized

        before_each(function()
            resized = 0
            screen.getRotationMode = function()
                return 0
            end
            local function turn(name)
                return {
                    onSetRotationMode = function(_, rotation)
                        turned = { name, rotation }
                    end,
                }
            end
            helper.stub("apps/filemanager/filemanager", { instance = turn("files") })
            helper.stub("apps/reader/readerui", { instance = { view = turn("book") } })
            window = {}
            ScreenSize.onResize(window, "laying it out", function()
                resized = resized + 1
            end)
            ScreenSize.turnWith(window)
            require("ui/uimanager"):show(window)
        end)

        -- as its sensor only tells the window in front, which left the results behind it as they were
        it("lays out what's behind the window too, but not the book, which is by then", function()
            local UIManager = require("ui/uimanager")
            local laid_out = {}
            local function shown(name)
                -- (as KOReader's own are, by what all of their kind do)
                local Window = {
                    onScreenResize = function(_, size)
                        table.insert(laid_out, { name, size.w })
                    end,
                }
                return setmetatable({}, { __index = Window })
            end
            local reader = require("apps/reader/readerui").instance
            reader.onScreenResize = shown("book").onScreenResize
            -- as another plugin has its own way, e.g. ZenOS's home screen, which closed what was over it
            local home = {
                onScreenResize = function()
                    error("not the home screen")
                end,
            }
            for i, widget in ipairs({ reader, {}, home, shown("results") }) do
                table.insert(UIManager._window_stack, i, { widget = widget })
            end
            assert.is_true(window:onSetRotationMode(1))
            assert.are.same({ { "results", screen:getSize().w } }, laid_out)
            assert.are.equal(1, resized)
        end)

        it("turns the book or the file browser behind along with the window", function()
            assert.is_true(window:onSetRotationMode(1))
            assert.are.same({ "book", 1 }, turned)
            assert.are.equal(1, resized)

            require("apps/reader/readerui").instance = nil
            assert.is_true(window:onSetRotationMode(3))
            assert.are.same({ "files", 3 }, turned)
        end)

        -- as SimpleUI closes its home screen and opens it again, which hid the results
        it("stays in front of a home screen that opens again", function()
            local stack = require("ui/uimanager")._window_stack
            local files = require("apps/filemanager/filemanager").instance
            local home, message, results = { covers_fullscreen = true }, {}, { covers_fullscreen = true }
            require("apps/reader/readerui").instance = nil
            table.insert(stack, 1, { widget = files })
            table.insert(stack, 2, { widget = results })
            files.onSetRotationMode = function()
                table.insert(stack, { widget = home })
                table.insert(stack, { widget = message })
            end
            window:onSetRotationMode(1)
            -- and stays where it is from then on, with nothing else moved
            helper.runScheduled()
            assert.are.equal(5, #stack)
            for i, widget in ipairs({ files, home, results, window, message }) do
                assert.are.equal(widget, stack[i].widget)
            end
        end)

        it("does nothing where it's that way up already", function()
            assert.is_nil(window:onSetRotationMode(0))
            assert.is_nil(window:onSetRotationMode(nil))
            assert.is_nil(turned)
            assert.are.equal(0, resized)
        end)
    end)
end)
