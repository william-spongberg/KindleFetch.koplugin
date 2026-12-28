local http = require("socket.http")
local StringUtil = require("util.stringutil")

-- the proxy Kindle Fetch goes through: KOReader's HTTP proxy where it's on, for everything, as KOReader's HTTP uses it
local ProxyUtil = {}

-- KOReader's HTTP proxy, as it's in use (from its network settings, or its defaults), or nil when it's off
function ProxyUtil.get()
    local url = http.PROXY
    return type(url) == "string" and url ~= "" and url or nil
end

-- the proxy for url: none on the local network, which a proxy on the internet can't reach, otherwise KOReader's
function ProxyUtil.forUrl(url)
    return not StringUtil.isLocalUrl(url) and ProxyUtil.get() or nil
end

-- the proxy's address without who it's logged into as, up to the last @, as the password can have an @ or / in it too
function ProxyUtil.describe(url)
    local scheme, rest = url:match("^(%a[%w+.-]*://)(.*)$")
    return (scheme or "") .. (rest or url):gsub("^.*@", "")
end

return ProxyUtil
