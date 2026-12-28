local StringUtil = require("util.stringutil")
local lfs = require("libs/libkoreader-lfs")
local LogUtil = require("util.logutil")
local ffiutil = require("ffi/util")
local T = ffiutil.template
local _ = require("gettext")

local FileUtil = {}

-- how many bytes there has to be room for in a folder that's saved in (see checkWritableDir)
FileUtil.MIN_ROOM = 64 * 1024
-- why a folder can't be saved in when there's no room for even that
FileUtil.FULL = _("it's full")

-- the size in bytes of the file at path, or 0 if it doesn't exist / can't be opened yet
function FileUtil.getSize(path)
    local f = StringUtil.assertValidString(path) and io.open(path, "rb")
    if not f then
        return 0
    end
    local size = f:seek("end")
    f:close()
    return size or 0
end

-- the trimmed contents of a small text file, or nil if it doesn't exist yet
function FileUtil.readFile(path)
    local f = StringUtil.assertValidString(path) and io.open(path, "r")
    if not f then
        return nil
    end
    local content = f:read("*a")
    f:close()
    return content and StringUtil.trim(content)
end

-- write content to a small text file: true, or nil and why not (when storage is full, it may only be said on closing)
function FileUtil.writeFile(path, content)
    if not StringUtil.assertValidString(path) then
        return nil, _("no file to write to")
    elseif content == nil then
        return nil, _("nothing to write")
    end

    local f, open_err = io.open(path, "w")
    if not f then
        return nil, open_err
    end

    local written, write_err = f:write(content)
    local closed, close_err = f:close()
    if not (written and closed) then
        return nil, write_err or close_err
    end
    return true
end

-- remove the file at path, if there is one
function FileUtil.removeFile(path)
    if StringUtil.assertValidString(path) then
        os.remove(path)
    end
end

-- whether there's a file at path
function FileUtil.isValidFile(path)
    return StringUtil.assertValidString(path) and lfs.attributes(path, "mode") == "file"
end

-- whether there's a folder at path
function FileUtil.isValidDirectory(path)
    return StringUtil.assertValidString(path) and lfs.attributes(path, "mode") == "directory"
end

-- the folder the file at path is in, without the / after it, unless that's all it is
function FileUtil.folderOf(path)
    local folder = path:match("^(.*)/[^/]*$")
    return folder ~= "" and folder or "/"
end

-- path with the first number after its name that no file has, from 2, e.g. "Dune (2).epub"
function FileUtil.unusedPath(path)
    local name, extension = path:match("^(.*[^/])(%.[^./]+)$")
    for number = 2, math.huge do
        local unused = string.format("%s (%d)%s", name or path, number, extension or "")
        if not lfs.attributes(unused, "mode") then
            return unused
        end
    end
end

-- remove a folder and all in it, without following links out of it: true (also if there's none), or nil and why not
function FileUtil.removeDir(path)
    if not FileUtil.isValidDirectory(path) then
        return true
    end
    local names, err = FileUtil.listDir(path)
    if not names then
        return nil, err
    end
    for __, name in ipairs(names) do
        local child = path .. "/" .. name
        local remove = lfs.symlinkattributes(child, "mode") == "directory" and FileUtil.removeDir or os.remove
        local ok, child_err = remove(child)
        if not ok then
            return nil, child_err
        end
    end
    return os.remove(path)
end

-- whether files can be saved in a folder: true, or nil and why not: gone, e.g. with its SD card out, unwritable or full
function FileUtil.checkWritableDir(path)
    if not FileUtil.isValidDirectory(path) then
        return nil, _("it doesn't exist")
    end
    local check_path = path .. "/.kindlefetch_write_check"
    local ok, err = FileUtil.writeFile(check_path, "")
    -- (an empty file can be written even when it's full)
    local has_room = ok and FileUtil.writeFile(check_path, string.rep("\0", FileUtil.MIN_ROOM))
    FileUtil.removeFile(check_path)
    if not ok then
        -- (without the file's name, which the error starts with)
        return nil, T(_("it can't be written to (%1)"), tostring(err):match("^.*/[^:]*: (.+)$") or tostring(err))
    elseif not has_room then
        return nil, FileUtil.FULL
    end
    return true
end

-- how many bytes there's room for in a folder, and which storage it's on, or nil where that isn't known
function FileUtil.freeSpace(path)
    if not FileUtil.isValidDirectory(path) then
        return nil
    end
    local total, free = ffiutil.df(path)
    if total and total > 0 then
        return free, lfs.attributes(path, "dev")
    end
end

-- the names in a folder (without . and ..), or nil and why not, as lfs.dir raises errors, which KOReader would exit on
function FileUtil.listDir(path)
    local names = {}
    local ok, err = pcall(function()
        for name in lfs.dir(path) do
            if name ~= "." and name ~= ".." then
                table.insert(names, name)
            end
        end
    end)
    if not ok then
        LogUtil.warn("could not read the folder", path .. ":", tostring(err))
        return nil, tostring(err)
    end
    return names
end

return FileUtil
