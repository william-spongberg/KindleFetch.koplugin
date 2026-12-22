-- the numbers books are published with, of 10 or 13 digits, the last checking the others (an X being 10)
local Isbn = {}

-- the ISBN that's all there is in text, whether or not its last digit is right, as sites have it, without hyphens,
-- spaces or "ISBN" before it, or nil where it's something else
function Isbn.digits(text)
    local isbn = text:upper():gsub("^%s*ISBN%-1[03]", ""):gsub("^%s*ISBN", "")
    -- (dashes like – too)
    isbn = isbn:gsub("\226\128[\144-\149]", ""):gsub("[%s%-:]", "")
    if #isbn == 13 and isbn:find("^97[89]%d+$") or #isbn == 10 and isbn:find("^%d+X?$") then
        return isbn
    end
end

-- whether text is an ISBN, by its last digit, so not just any number that's as long
function Isbn.isValid(text)
    local isbn = Isbn.digits(text)
    if not isbn then
        return false
    end
    local sum = 0
    for i = 1, #isbn do
        local digit = tonumber(isbn:sub(i, i)) or 10
        sum = sum + digit * (#isbn == 10 and 11 - i or i % 2 == 0 and 3 or 1)
    end
    return sum % (#isbn == 10 and 11 or 10) == 0
end

return Isbn
