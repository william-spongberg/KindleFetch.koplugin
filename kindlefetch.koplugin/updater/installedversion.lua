local FileUtil = require("util.fileutil")
local PathUtil = require("util.pathutil")

-- the version of Kindle Fetch there is, and the one that's running, which KOReader loaded as it started
local InstalledVersion = {}

-- the one installed, e.g. "1.0", or nil if it can't be read
function InstalledVersion.now()
    local version = FileUtil.readFile(PathUtil.getPluginPath() .. "/version.txt")
    return version and version:match("^%s*(.-)%s*$")
end

InstalledVersion.running = InstalledVersion.now()

-- the one that's installed but not running until KOReader restarts, or nil where it's running already
function InstalledVersion.waiting()
    local now = InstalledVersion.now()
    return InstalledVersion.running and now ~= InstalledVersion.running and now or nil
end

return InstalledVersion
