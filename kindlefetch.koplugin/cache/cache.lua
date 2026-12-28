local LuaSettings = require("luasettings")
local DataStorage = require("datastorage")
local LogUtil = require("util.logutil")
local Guard = require("util.guard")

local KindleFetchCache = {}

-- how long after the last entry was stored the cache is saved, in seconds (see saveSoon): long enough for a search's
-- other sites to answer
local SAVE_DELAY = 10

-- a cache with these options:
-- filename: what it's saved as, in KOReader's settings folder
-- expiry: how long entries last in seconds, or what gives that, or nil for good
-- max_entries: how many are kept, the oldest being pushed out, or nil for any number
-- makeKey: the key for what get, set and the others are given, where that isn't the key itself
-- onEvict: called with the key and value of an entry that has expired or been pushed out by newer ones
-- keep_expired: whether expired entries are kept rather than deleted, for when there's nothing newer (see peek)
function KindleFetchCache:new(opts)
    self.__index = self
    return setmetatable(opts, self)
end

function KindleFetchCache.makeKey(key)
    return key
end

function KindleFetchCache:getExpiry()
    return type(self.expiry) == "function" and self.expiry() or self.expiry
end

function KindleFetchCache:count()
    local count = 0

    for _ in pairs(self.cache) do
        count = count + 1
    end

    return count
end

function KindleFetchCache:delete(key)
    LogUtil.debug("deleting cache entry:", key)

    self.cache[key] = nil
end

-- delete an entry that has expired, or been pushed out by newer ones, letting the cache's owner clean up after it
function KindleFetchCache:evict(key)
    local entry = self.cache[key]
    self:delete(key)
    if type(entry) == "table" and self.onEvict then
        self.onEvict(key, entry.value)
    end
end

-- a number saved with an entry, or nil where there's none, as in one stored by an older version, or saved wrongly
local function numberIn(entry, field)
    return type(entry) == "table" and tonumber(entry[field]) or nil
end

-- whether an entry was stored longer ago than expiry, also when its time is missing or ahead of a clock put back
local function hasExpired(entry, expiry)
    if not expiry then
        return false
    end
    local timestamp, now = numberIn(entry, "timestamp"), os.time()
    return not timestamp or timestamp > now or now - timestamp > expiry
end

-- whether an entry was stored before another, or can't be told to have been stored after it
local function isOlder(entry, other)
    local seq, other_seq = numberIn(entry, "seq") or 0, numberIn(other, "seq") or 0
    if seq ~= other_seq then
        return seq < other_seq
    end
    return (numberIn(entry, "timestamp") or -math.huge) < (numberIn(other, "timestamp") or -math.huge)
end

function KindleFetchCache:removeOldest()
    local oldest_key
    for key, entry in pairs(self.cache) do
        if oldest_key == nil or isOlder(entry, self.cache[oldest_key]) then
            oldest_key = key
        end
    end
    self:evict(oldest_key)
end

-- read the cache's file, once, rather than all of it again every time the cache is saved
function KindleFetchCache:load()
    if self.file then
        return
    end

    self.file = LuaSettings:open(DataStorage:getSettingsDir() .. "/" .. self.filename)
    self.cache = type(self.file.data) == "table" and self.file.data or {}
    -- entries are numbered as they're stored, as their time goes back with the clock, which had the newest covers
    -- pushed out
    self.last_seq = 0
    for _, entry in pairs(self.cache) do
        self.last_seq = math.max(self.last_seq, numberIn(entry, "seq") or 0)
    end
end

function KindleFetchCache:save()
    self:load()

    -- drop expired entries, which would otherwise stay until they're looked up again
    if not self.keep_expired then
        local expiry = self:getExpiry()
        for key, entry in pairs(self.cache) do
            if hasExpired(entry, expiry) then
                self:evict(key)
            end
        end
    end

    while self.max_entries and self:count() > self.max_entries do
        self:removeOldest()
    end

    self.file.data = self.cache
    self.file:flush()
    self.unsaved = nil
end

-- save the cache in a while, once for all that's stored until then, as the whole file is written each time, which holds
-- KOReader up
function KindleFetchCache:saveSoon()
    self.unsaved = (self.unsaved or 0) + 1
    local unsaved = self.unsaved
    Guard.scheduleIn(SAVE_DELAY, "saving " .. self.filename, function()
        -- (unless more has been stored since, which is waited for too)
        if self.unsaved == unsaved then
            self:save()
        end
    end, Guard.quiet)
end

-- save what's waiting to be (see saveSoon) now, e.g. as KOReader exits
function KindleFetchCache:saveNow()
    if self.unsaved then
        self:save()
    end
end

function KindleFetchCache:get(...)
    self:load()

    local key = self.makeKey(...)
    LogUtil.debug("checking cache for key:", key)

    local entry = self.cache[key]
    if entry == nil then
        return nil
    end

    local is_entry = type(entry) == "table"
    if not is_entry or hasExpired(entry, self:getExpiry()) then
        LogUtil.debug("cache expired for key:", key)

        if not is_entry or not self.keep_expired then
            self:evict(key)
            self:save()
        end
        return nil
    end

    LogUtil.debug("cache hit for key:", key)
    return entry.value
end

-- what's stored for the key, however long ago, where expired entries are kept (see keep_expired)
function KindleFetchCache:peek(...)
    self:load()
    local entry = self.cache[self.makeKey(...)]
    return type(entry) == "table" and entry.value or nil
end

-- store an entry without saving the cache, so that several can be stored and then saved together (see saveSoon)
function KindleFetchCache:put(value, ...)
    self:load()

    local key = self.makeKey(...)

    self.last_seq = self.last_seq + 1
    self.cache[key] = {
        timestamp = os.time(),
        seq = self.last_seq,
        value = value,
    }

    LogUtil.debug("stored cache entry:", key)
end

function KindleFetchCache:set(value, ...)
    self:put(value, ...)
    self:save()
end

function KindleFetchCache:clear()
    LogUtil.debug("clearing cache")

    self:load()
    self.cache = {}
    self.last_seq = 0
    self:save()
end

-- the entry stored for the key, if it's a list, and what's in that but value, in a new list, as callers may still be
-- looping over the old one
local function listWithout(cache, value, ...)
    cache:load()
    local entry = cache.cache[cache.makeKey(...)]
    if type(entry) ~= "table" or type(entry.value) ~= "table" then
        return nil
    end

    local others = {}
    for _, other in ipairs(entry.value) do
        if other ~= value then
            table.insert(others, other)
        end
    end
    return entry, others
end

function KindleFetchCache:deleteValueFromKey(value, ...)
    local entry, others = listWithout(self, value, ...)
    if not entry then
        return
    end

    entry.value = others
    if #others == 0 then
        self:delete(self.makeKey(...))
    end
    self:save()
end

-- put value first (or last, see moveValueToBack) in the list cached under the key, keeping when it was cached, so it
-- expires when it would have
function KindleFetchCache:moveValueToFront(value, ...)
    local entry, others = listWithout(self, value, ...)
    -- (where it's in there, and not first already)
    if entry and #others < #entry.value and entry.value[1] ~= value then
        table.insert(others, 1, value)
        entry.value = others
        self:save()
    end
end

function KindleFetchCache:moveValueToBack(value, ...)
    local entry, others = listWithout(self, value, ...)
    if entry and #others < #entry.value and entry.value[#entry.value] ~= value then
        table.insert(others, value)
        entry.value = others
        self:save()
    end
end

return KindleFetchCache
