local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local ffiUtil = require("ffi/util")

-- the version before the last update, kept beside it to go back to, needing only KOReader, as SafeMode uses it
local Rollback = {}

-- the version gone back to since KOReader started
local gone_back_to

-- where the version before is kept
function Rollback.previousPath(plugin_path)
    return plugin_path .. ".previous"
end

-- where the version installed waits while they're swapped
local function swapPath(plugin_path)
    return plugin_path .. ".swap"
end

-- finish going back that was cut short, e.g. by the battery running out, as what it left stopped every later one
local function finishSwap(plugin_path)
    local swap, previous = swapPath(plugin_path), Rollback.previousPath(plugin_path)
    local mode = lfs.symlinkattributes(swap, "mode")
    if not mode then
        return
    end
    logger.info("KindleFetch:", "finishing going back, which was cut short")
    if not lfs.attributes(previous, "mode") then
        os.rename(swap, previous)
    elseif mode == "link" then
        -- without what it links to
        os.remove(swap)
    else
        pcall(ffiUtil.purgeDir, swap)
    end
end

local function readVersion(folder)
    local f = io.open(folder .. "/version.txt", "r")
    if not f then
        return nil
    end
    local version = (f:read("*a") or ""):match("^%s*(.-)%s*$")
    f:close()
    return version ~= "" and version or nil
end

-- the version installed, e.g. "0.8", or nil when it doesn't say
function Rollback.installedVersion(plugin_path)
    return readVersion(plugin_path)
end

-- the version kept from before, e.g. "0.7", or nil when none is
function Rollback.previousVersion(plugin_path)
    finishSwap(plugin_path)
    local previous = Rollback.previousPath(plugin_path)
    if lfs.attributes(previous .. "/main.lua", "mode") ~= "file" then
        return nil
    end
    return readVersion(previous) or "?"
end

-- the version gone back to that KOReader hasn't restarted to use yet, or nil, as once another is installed over it
function Rollback.goneBackTo(plugin_path)
    return gone_back_to == (readVersion(plugin_path) or "?") and gone_back_to or nil
end

-- swap the installed and kept versions, to go forward again. returns true, or nil and why, leaving them as they were
function Rollback.goBack(plugin_path)
    local previous = Rollback.previousPath(plugin_path)
    local swap = swapPath(plugin_path)
    finishSwap(plugin_path)
    logger.info("KindleFetch:", "going back from", readVersion(plugin_path), "to", readVersion(previous))

    local ok, err = os.rename(plugin_path, swap)
    if not ok then
        logger.warn("KindleFetch:", "could not move", plugin_path, "aside to", swap .. ":", err)
        return nil, err
    end
    ok, err = os.rename(previous, plugin_path)
    if not ok then
        logger.warn("KindleFetch:", "could not move", previous, "into place:", err)
        local restored, restore_err = os.rename(swap, plugin_path)
        if not restored then
            logger.err("KindleFetch:", "could not put", swap, "back:", restore_err)
        end
        return nil, err
    end
    gone_back_to = readVersion(plugin_path) or "?"
    ok, err = os.rename(swap, previous)
    if not ok then
        -- which leaves it gone back all the same, only without a version to go forward to
        logger.warn("KindleFetch:", "could not keep", swap, "as", previous .. ":", err)
    end
    return true
end

return Rollback
