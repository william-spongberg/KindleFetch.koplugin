local LogUtil = require("util.logutil")

local ShellUtil = {}

-- str in single quotes, as the shell takes it as it is
function ShellUtil.quote(str)
    return "'" .. tostring(str):gsub("'", "'\\''") .. "'"
end

-- what cmd prints, or "" where the shell to run it can't be started
function ShellUtil.output(cmd)
    local pipe = io.popen(cmd)
    if not pipe then
        return ""
    end
    local output = pipe:read("*a")
    pipe:close()
    return output or ""
end

-- run a step done with shell commands, each %s in cmd being the next of the paths given, quoted: true, or nil and the
-- command's own words or exit code, logged with the step
function ShellUtil.run(step, cmd, ...)
    local paths = {}
    for i, path in ipairs({ ... }) do
        paths[i] = ShellUtil.quote(path)
    end
    local output = ShellUtil.output(string.format("(" .. cmd .. ') 2>&1; echo "exit $?"', unpack(paths)))
    local said, exit_code = output:match("^(.-)%s*exit (%d+)%s*$")
    if exit_code == "0" then
        return true
    end
    said = said and said ~= "" and said or "exit code " .. tostring(exit_code)
    LogUtil.warn("could not", step .. ":", said)
    return nil, said
end

return ShellUtil
