local logger = require("logger")
local SafeMode = require("safemode")

-- load Kindle Fetch, or SafeMode's menu where it fails, so a broken update can be fixed without copying over USB
local loaded, KindleFetch = xpcall(require, debug.traceback, "kindlefetch")
if not loaded or type(KindleFetch) ~= "table" then
    -- (which loads too, e.g. left empty by the power going before an update was written out)
    local err = loaded and "kindlefetch.lua is empty or damaged" or KindleFetch
    logger.err("KindleFetch:", "could not load Kindle Fetch:", err)
    return SafeMode.new(err)
end

-- and when starting it goes wrong, which KOReader would leave it out of its menu for
local init = KindleFetch.init
function KindleFetch:init()
    local started, err = xpcall(init, debug.traceback, self)
    if not started then
        logger.err("KindleFetch:", "could not start Kindle Fetch:", err)
        SafeMode.takeOver(self, err)
    end
end

return KindleFetch
