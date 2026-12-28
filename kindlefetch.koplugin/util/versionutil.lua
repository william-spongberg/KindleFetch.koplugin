local VersionUtil = {}

-- parse a version string like "7.68.0", "0.2", or "1" into a table {major, minor, patch}
function VersionUtil.parseVersion(version_str)
    if type(version_str) ~= "string" then
        return nil
    end

    local major, minor, patch = version_str:match("^(%d+)%.?(%d*)%.?(%d*)")
    if not major then
        return nil
    end

    return {
        major = tonumber(major),
        minor = tonumber(minor) or 0,
        patch = tonumber(patch) or 0,
        str = version_str,
    }
end

-- compare two version tables: returns -1 if v1 < v2, 0 if equal, 1 if v1 > v2
function VersionUtil.compareVersions(v1, v2)
    if not v1 or not v2 then
        return nil
    end
    for __, part in ipairs({ "major", "minor", "patch" }) do
        if v1[part] ~= v2[part] then
            return v1[part] < v2[part] and -1 or 1
        end
    end
    return 0
end

return VersionUtil
