-- reads and writes bencode, the format of torrents and of what BitTorrent's peers send each other (see BEP 3)
local Bencode = {}

-- how deep lists and dictionaries can be in what's read, as it can come from anyone on the network
Bencode.MAX_DEPTH = 64
-- the most digits an integer can have, as Lua's numbers are only exact up to 2^53
local MAX_DIGITS = 15

-- marks a table to be written as a list even when it's empty, which would otherwise be written as a dictionary
local LIST = {}

-- t, to be written as a list (see encode)
function Bencode.list(t)
    return setmetatable(t or {}, LIST)
end

local byte, sub, find = string.byte, string.sub, string.find
local I, L, D, E, ZERO, NINE = byte("i"), byte("l"), byte("d"), byte("e"), byte("0"), byte("9")

-- what's wrong at pos, for the error decode returns
local function wrong(what, pos)
    return string.format("%s at byte %d", what, pos)
end

local decodeAt

-- the integer starting at pos ("i42e"), and where what follows it starts, or nil and what's wrong
local function decodeInteger(data, pos)
    local last = find(data, "e", pos + 1, true)
    if not last then
        return nil, wrong("an unfinished integer", pos)
    end
    local text = sub(data, pos + 1, last - 1)
    local digits = text:match("^%-?(%d+)$")
    if not digits then
        return nil, wrong("an integer that isn't one", pos)
    elseif (#digits > 1 and digits:find("^0")) or text == "-0" then
        return nil, wrong("an integer with a leading zero", pos)
    elseif #digits > MAX_DIGITS then
        return nil, wrong("too big an integer", pos)
    end
    return tonumber(text), last + 1
end

-- the string starting at pos ("4:spam"), and where what follows it starts, or nil and what's wrong
local function decodeString(data, pos, state)
    local colon = find(data, ":", pos, true)
    local digits = colon and sub(data, pos, colon - 1)
    if not digits or not digits:find("^%d+$") then
        return nil, wrong("an unfinished string", pos)
    elseif #digits > 1 and digits:find("^0") then
        return nil, wrong("a string's length with a leading zero", pos)
    elseif #digits > MAX_DIGITS then
        return nil, wrong("too long a string", pos)
    end
    local length = tonumber(digits)
    if length > state.max_string then
        return nil, wrong("too long a string", pos)
    elseif colon + length > #data then
        return nil, wrong("a string cut short", pos)
    end
    return sub(data, colon + 1, colon + length), colon + length + 1
end

-- the list starting at pos ("l4:spame"), and where what follows it starts, or nil and what's wrong
local function decodeList(data, pos, depth, state)
    -- (marked, so an empty one is written back as a list)
    local list = Bencode.list()
    pos = pos + 1
    while byte(data, pos) ~= E do
        if pos > #data then
            return nil, wrong("an unfinished list", pos)
        end
        local value, next_pos = decodeAt(data, pos, depth + 1, state)
        if value == nil then
            return nil, next_pos
        end
        list[#list + 1] = value
        pos = next_pos
    end
    return list, pos + 1
end

-- the dictionary starting at pos ("d3:cow3:mooe"), noting where it starts and ends in state.spans, or nil and why
local function decodeDictionary(data, pos, depth, state)
    local dictionary, first, last_key = {}, pos, nil
    pos = pos + 1
    while byte(data, pos) ~= E do
        if pos > #data then
            return nil, wrong("an unfinished dictionary", pos)
        end
        local first_byte = byte(data, pos)
        if not (first_byte >= ZERO and first_byte <= NINE) then
            return nil, wrong("a dictionary key that isn't a string", pos)
        end
        local key, value_pos = decodeString(data, pos, state)
        if not key then
            return nil, value_pos
        end
        -- in order of their bytes, as LuaJIT compares strings, each once
        if last_key and last_key >= key then
            return nil, wrong("a dictionary's keys out of order", pos)
        end
        local value, next_pos = decodeAt(data, value_pos, depth + 1, state)
        if value == nil then
            return nil, next_pos
        end
        dictionary[key] = value
        last_key = key
        pos = next_pos
    end
    state.spans[dictionary] = { first, pos }
    return dictionary, pos + 1
end

-- the value starting at pos, and where what follows it starts, or nil and what's wrong
function decodeAt(data, pos, depth, state)
    if depth > state.max_depth then
        return nil, wrong("lists or dictionaries nested too deep", pos)
    end
    local first_byte = byte(data, pos)
    if first_byte == I then
        return decodeInteger(data, pos)
    elseif first_byte == L then
        return decodeList(data, pos, depth, state)
    elseif first_byte == D then
        return decodeDictionary(data, pos, depth, state)
    elseif first_byte and first_byte >= ZERO and first_byte <= NINE then
        return decodeString(data, pos, state)
    elseif not first_byte then
        return nil, wrong("nothing", pos)
    end
    return nil, wrong("something that isn't bencode", pos)
end

-- the value data holds: integers as numbers, strings as they are, lists as arrays, dictionaries as tables; then where
-- what follows it starts (only allowed with opts.trailing, as BEP 9 sends bytes after it); or nil and what's wrong.
-- opts: start (where to start), max_string (the longest string it can have), max_depth, trailing, and spans, a table
-- given where each dictionary's first and last bytes in data are wanted, by dictionary, e.g. for a torrent's info hash
function Bencode.decode(data, opts)
    opts = opts or {}
    if type(data) ~= "string" then
        return nil, "not a string"
    end
    local state = {
        spans = opts.spans or {},
        max_string = opts.max_string or #data,
        max_depth = opts.max_depth or Bencode.MAX_DEPTH,
    }
    local value, next_pos = decodeAt(data, opts.start or 1, 1, state)
    if value == nil then
        return nil, next_pos
    end
    if next_pos <= #data and not opts.trailing then
        return nil, wrong("more after the value", next_pos)
    end
    return value, next_pos
end

-- whether t is written as a list: marked as one (see list), or with only the keys 1 to its length
local function isList(t)
    if getmetatable(t) == LIST then
        return true
    end
    local count = 0
    for __ in pairs(t) do
        count = count + 1
    end
    return count > 0 and count == #t
end

local encodeInto

-- add each part of value as bencode to parts
function encodeInto(value, parts)
    local kind = type(value)
    if kind == "number" then
        if value ~= math.floor(value) or math.abs(value) >= 2 ^ 53 then
            error("bencode can't hold the number " .. tostring(value), 3)
        end
        parts[#parts + 1] = string.format("i%de", value)
    elseif kind == "string" then
        parts[#parts + 1] = #value .. ":" .. value
    elseif kind == "table" and isList(value) then
        parts[#parts + 1] = "l"
        for __, item in ipairs(value) do
            encodeInto(item, parts)
        end
        parts[#parts + 1] = "e"
    elseif kind == "table" then
        local keys = {}
        for key in pairs(value) do
            if type(key) ~= "string" then
                error("a bencode dictionary's keys are strings, not " .. tostring(key), 3)
            end
            keys[#keys + 1] = key
        end
        -- in order of their bytes, as the specification says (and LuaJIT compares strings)
        table.sort(keys)
        parts[#parts + 1] = "d"
        for __, key in ipairs(keys) do
            parts[#parts + 1] = #key .. ":" .. key
            encodeInto(value[key], parts)
        end
        parts[#parts + 1] = "e"
    else
        error("bencode can't hold a " .. kind, 3)
    end
end

-- value as bencode: numbers (whole ones) as integers, strings, arrays as lists and other tables as dictionaries
function Bencode.encode(value)
    local parts = {}
    encodeInto(value, parts)
    return table.concat(parts)
end

return Bencode
