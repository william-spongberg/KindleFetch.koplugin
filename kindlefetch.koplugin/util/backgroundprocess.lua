local ffiutil = require("ffi/util")
local FileUtil = require("util.fileutil")
local LogUtil = require("util.logutil")
local Guard = require("util.guard")
local ShellUtil = require("util.shellutil")
local Errors = require("util.errors")
local _ = require("gettext")

-- what runs in the background, curl in a shell or a process of KOReader's own, saving its exit code to a file
local BackgroundProcess = {}
BackgroundProcess.__index = BackgroundProcess

-- where running processes are listed (changed by the tests)
BackgroundProcess.PROC_DIR = "/proc"
-- how often a process that has finished is looked for again, to collect it (see collectPid)
local COLLECT_INTERVAL = 1

-- the process with pid, which saves its exit code to exit_file once it has finished
function BackgroundProcess.new(pid, exit_file)
    return setmetatable({ pid = pid, exit_file = exit_file }, BackgroundProcess)
end

function BackgroundProcess.isPidRunning(pid)
    if not pid then
        return false
    end

    -- downloads are checked on twice a second, so look in /proc rather than starting a shell each time to ask kill
    local stat = FileUtil.readFile(string.format("%s/%d/stat", BackgroundProcess.PROC_DIR, pid))
    if stat then
        -- a process that has finished, but hasn't been cleaned up yet, isn't running
        return stat:match(".*%)%s+(%a)") ~= "Z"
    elseif FileUtil.readFile(BackgroundProcess.PROC_DIR .. "/self/stat") then
        return false
    end
    return os.execute(string.format("kill -0 %d 2>/dev/null", pid)) == 0
end

-- the pids of the processes of KOReader's own there are (see run), until they're collected
local own = {}

-- stop a process started in the background (see saveExitCode), whose shell passes the signal on to curl
function BackgroundProcess.killPid(pid)
    -- as on a computer SDL has KOReader's own catch the signal, and carry on
    if own[pid] then
        ffiutil.terminateSubProcess(pid)
    elseif pid then
        os.execute(string.format("kill %d 2>/dev/null", pid))
    end
end

-- the exit code once it has finished, or nil while it runs, or while the shell is still writing it to the empty file
function BackgroundProcess.getExitCode(exit_file)
    local exit_code = tonumber(FileUtil.readFile(exit_file))
    if exit_code then
        FileUtil.removeFile(exit_file)
    end
    return exit_code
end

-- run cmd in a shell that saves its exit code to exit_file, passing a kill on to cmd, which would otherwise carry on
-- (config_file: what curl was given its options in, if anything, removed once it has finished with them)
function BackgroundProcess.saveExitCode(cmd, exit_file, config_file)
    return string.format(
        "(trap 'kill $c 2>/dev/null' TERM; %s & c=$!; wait $c; s=$?; "
            .. "if kill -0 $c 2>/dev/null; then wait $c; s=$?; fi; %secho $s > %s) >/dev/null 2>&1",
        cmd,
        config_file and string.format("rm -f %s; ", ShellUtil.quote(config_file)) or "",
        ShellUtil.quote(exit_file)
    )
end

function BackgroundProcess.echoPid(cmd)
    return string.format("%s & echo $!", cmd)
end

-- start cmd in the background, returning its pid, or nil and Errors.START_FAILED
function BackgroundProcess.spawn(cmd)
    local pipe = io.popen(BackgroundProcess.echoPid(cmd), "r")
    if not pipe then
        LogUtil.warn("could not start a shell to run curl")
        return nil, Errors.START_FAILED
    end
    local said = pipe:read("*l")
    pipe:close()

    local pid = tonumber(said)
    if not pid then
        LogUtil.warn("curl was started, but its pid wasn't given:", tostring(said))
        return nil, Errors.START_FAILED
    end
    return pid
end

-- run fn in a process of KOReader's own, saving what it returns to exit_file (1 on an error): its pid, or nil and why
function BackgroundProcess.run(what, fn, exit_file)
    local pid, err = ffiutil.runInSubProcess(function()
        local ok, exit_code = pcall(fn)
        if not ok then
            LogUtil.err(what, "went wrong:", tostring(exit_code))
            exit_code = 1
        end
        FileUtil.writeFile(exit_file, tostring(exit_code) .. "\n")
    end)
    if not pid then
        LogUtil.warn("could not start a process for", what .. ":", tostring(err))
        return nil, _("could not start downloading")
    end
    own[pid] = true
    return pid
end

-- collect a process of KOReader's own once done, or it's a zombie until KOReader closes (curl's are done at once)
function BackgroundProcess.collectPid(pid)
    if ffiutil.isSubProcessDone(pid) then
        own[pid] = nil
        return
    end
    Guard.scheduleIn(COLLECT_INTERVAL, "collecting a download's process", function()
        BackgroundProcess.collectPid(pid)
    end, Guard.quiet)
end

-- whether it's still running
function BackgroundProcess:isRunning()
    return not self.exited and BackgroundProcess.isPidRunning(self.pid)
end

-- its exit code once it has finished, or nil and whether it's still running (nil, false when it stopped without one)
function BackgroundProcess:poll()
    local exit_code = BackgroundProcess.getExitCode(self.exit_file)
    if not exit_code then
        if BackgroundProcess.isPidRunning(self.pid) then
            return nil, true
        end
        -- it may have finished between looking for its exit code and whether it was running
        exit_code = BackgroundProcess.getExitCode(self.exit_file)
    end
    self.exited = true
    return exit_code, false
end

-- stop it, unless it has finished already, as its pid may have gone to another process since
function BackgroundProcess:kill()
    if not self.exited then
        BackgroundProcess.killPid(self.pid)
    end
end

-- collect it, where it's KOReader's own (see collectPid), once it has finished
function BackgroundProcess:collect()
    BackgroundProcess.collectPid(self.pid)
end

-- stop it and collect it, as it's no longer needed
function BackgroundProcess:stop()
    self:kill()
    self:collect()
    self.exited = true
end

return BackgroundProcess
