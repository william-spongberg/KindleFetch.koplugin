local helper = require("helper")

describe("Isbn", function()
    local Isbn

    before_each(function()
        helper.reset()
        Isbn = require("util.isbn")
    end)

    it("reads one as sites have it, however it's written", function()
        for text, isbn in pairs({
            ["9780441172719"] = "9780441172719",
            [" 978-0-441-17271-9 "] = "9780441172719",
            ["978–0–441–17271–9"] = "9780441172719",
            ["ISBN-13: 978 0 441 17271 9"] = "9780441172719",
            ["ISBN 0-8044-2957-x"] = "080442957X",
            ["ISBN-10 0141439513"] = "0141439513",
            -- (with its last digit wrong, which it's told apart by below)
            ["9780441172710"] = "9780441172710",
        }) do
            assert.are.equal(isbn, Isbn.digits(text))
        end
    end)

    it("doesn't take anything else for one", function()
        for _, text in ipairs({ "", "Don Quixote", "1984", "978044117271", "1234567890128", "0141439513 dune", "X" }) do
            assert.is_nil(Isbn.digits(text))
            assert.is_false(Isbn.isValid(text))
        end
    end)

    it("tells one with a wrong digit by its last", function()
        for _, isbn in ipairs({ "9780441172719", "080442957X", "0141439513" }) do
            assert.is_true(Isbn.isValid(isbn))
        end
        for _, isbn in ipairs({ "9780441172710", "0141439512", "0804429570" }) do
            assert.is_false(Isbn.isValid(isbn))
        end
    end)
end)
