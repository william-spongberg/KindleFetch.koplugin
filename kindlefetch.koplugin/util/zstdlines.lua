local ffi = require("ffi")

-- reads a file's lines a few at a time, decompressing it as it goes where it's compressed with zstd (as Anna's
-- Archive's metadata is, at many gigabytes), with the libzstd KOReader comes with, as its own ffi/zstd only
-- decompresses all of a file at once
local ZstdLines = {}

-- how much of the file is read at a time
local CHUNK_SIZE = 128 * 1024
-- what a zstd frame starts with
local MAGIC = "\40\181\47\253"

-- libzstd, with what's needed of it declared, or nil and why not
local zstd
local function loadZstd()
    if zstd then
        return zstd
    end
    if not pcall(require, "ffi/zstd_h") then
        pcall(
            ffi.cdef,
            [[
            typedef struct ZSTD_DCtx_s ZSTD_DCtx;
            ZSTD_DCtx *ZSTD_createDCtx(void);
            size_t ZSTD_freeDCtx(ZSTD_DCtx *);
            unsigned ZSTD_isError(size_t);
            const char *ZSTD_getErrorName(size_t);
            ]]
        )
    end
    -- (named for Kindle Fetch, as KOReader may declare these one day)
    pcall(
        ffi.cdef,
        [[
        typedef struct { const void *src; size_t size; size_t pos; } kindlefetch_zstd_in;
        typedef struct { void *dst; size_t size; size_t pos; } kindlefetch_zstd_out;
        size_t ZSTD_decompressStream(ZSTD_DCtx *, kindlefetch_zstd_out *, kindlefetch_zstd_in *);
        size_t ZSTD_DStreamOutSize(void);
        ]]
    )
    local ok, lib = pcall(function()
        return ffi.loadlib and ffi.loadlib("zstd", "1") or ffi.load("libzstd.so.1")
    end)
    if not ok then
        return nil, lib
    end
    zstd = lib
    return zstd
end

-- what reads the zstd-compressed file a piece at a time: each call the next text decompressed, or nil at its end
local function decompressor(file)
    local lib, err = loadZstd()
    if not lib then
        return nil, err
    end
    local context = ffi.gc(lib.ZSTD_createDCtx(), lib.ZSTD_freeDCtx)
    local out_size = tonumber(lib.ZSTD_DStreamOutSize())
    local out = ffi.new("char[?]", out_size)
    local input = ffi.new("kindlefetch_zstd_in")
    local output = ffi.new("kindlefetch_zstd_out")
    -- (kept, as input points into it)
    local chunk
    -- whether the last text filled what it's decompressed into, so there may be more of it without reading more
    local full = false
    -- whether the frame decompressed last has ended
    local ended = true
    return function()
        while true do
            if not full and input.pos >= input.size then
                chunk = file:read(CHUNK_SIZE)
                if not chunk then
                    if not ended then
                        error("the file ends part of the way through", 0)
                    end
                    return nil
                end
                input.src, input.size, input.pos = chunk, #chunk, 0
            end
            output.dst, output.size, output.pos = out, out_size, 0
            local result = lib.ZSTD_decompressStream(context, output, input)
            if lib.ZSTD_isError(result) ~= 0 then
                error(ffi.string(lib.ZSTD_getErrorName(result)), 0)
            end
            full, ended = output.pos == out_size, result == 0
            if output.pos > 0 then
                return ffi.string(out, output.pos)
            end
        end
    end
end

-- each line of the file at path, decompressed where it's compressed with zstd (whatever it's named), as io.lines gives
-- them; or nil and why not. A damaged file stops it with an error
function ZstdLines.lines(path)
    local file = io.open(path, "rb")
    if not file then
        return nil, "can't open " .. path
    end
    local start = file:read(4) or ""
    file:seek("set", 0)
    if start ~= MAGIC then
        file:close()
        return io.lines(path)
    end
    local nextText, err = decompressor(file)
    if not nextText then
        file:close()
        return nil, err
    end
    -- the text decompressed that hasn't been read yet, from position on
    local pending, position = "", 1
    local done = false
    return function()
        while not done do
            local newline = pending:find("\n", position, true)
            if newline then
                local line = pending:sub(position, newline - 1)
                position = newline + 1
                return line
            end
            local ok, text = pcall(nextText)
            if not ok or not text then
                done = true
                file:close()
                if not ok then
                    error(text, 0)
                end
                local rest = pending:sub(position)
                pending, position = "", 1
                return rest ~= "" and rest or nil
            end
            pending, position = pending:sub(position) .. text, 1
        end
    end
end

return ZstdLines
