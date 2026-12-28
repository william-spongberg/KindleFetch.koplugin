local http = require("socket.http")
local https = require("ssl.https")
local lfs = require("libs/libkoreader-lfs")
local CurlUtil = require("util.curlutil")
local CurlVersion = require("util.curlversion")
local LogUtil = require("util.logutil")
local Errors = require("util.errors")

-- KOReader's own HTTP, which checks no site's certificate itself, having it check them for what needs it (see Request)
local KoreaderHttp = {
    -- the authorities sites' certificates are checked with: KOReader's, which it has since 2026.07, or the system's
    AUTHORITIES = {
        "data/ca-bundle.crt",
        "/etc/ssl/certs/ca-certificates.crt",
        "/etc/ssl/cert.pem",
        "/etc/pki/tls/certs/ca-bundle.crt",
    },
}

-- the first of those there is, or nil
local function authorities()
    for __, path in ipairs(KoreaderHttp.AUTHORITIES) do
        if lfs.attributes(path, "mode") == "file" then
            return path
        end
    end
end

-- why request can't be sent safely with KOReader's HTTP, so isn't, or nil where it can, or needn't be
function KoreaderHttp.refusal(request)
    if not request.check_certificate then
        return nil
    end
    -- as luasocket has a proxy fetch https pages itself, rather than only pass on what's encrypted, as curl does
    if request.proxy then
        return Errors.UNSAFE_PROXY
    end
    if not authorities() then
        return CurlVersion.isOutdated() and Errors.UNCHECKED_CURL or Errors.UNCHECKED
    end
end

-- whether a site's certificate is for host, by the names in it, which can have * for all of their first part
function KoreaderHttp.isFor(certificate, host)
    -- (its subjectAltName, as browsers and curl go by)
    local names = certificate:extensions()["2.5.29.17"] or {}
    host = host:lower():gsub("%.$", "")
    for __, address in ipairs(names.iPAddress or {}) do
        if address:lower() == host then
            return true
        end
    end
    local domain = not host:find("^[%d.]+$") and host:match("^[^.]+%.(.+%..+)$")
    for __, name in ipairs(names.dNSName or {}) do
        name = name:lower()
        if name == host or domain and name == "*." .. domain then
            return true
        end
    end
    return false
end

-- how luasocket is to connect for a request that needs its site's certificate checked: as it does, then checking it
local function checkedConnection()
    -- (LuaSec checks who it's from, but not who it's for)
    local create = https.tcp({ verify = "peer", cafile = authorities() })
    return function()
        local connection = create()
        local connect = connection.connect
        function connection:connect(host, port)
            local ok, err = connect(self, host, port)
            if not ok then
                return nil, err
            end
            if not KoreaderHttp.isFor(self.sock:getpeercertificate(), host) then
                return nil, "the certificate isn't for " .. host
            end
            return 1
        end
        return connection
    end
end

-- http.request for request, through its proxy or none, returning what it raises (e.g. TLS errors), as KOReader exits,
-- and always headers with an answer
function KoreaderHttp.send(request, options)
    local refusal = KoreaderHttp.refusal(request)
    if refusal then
        return nil, refusal
    end
    options.proxy = request.proxy
    if request.check_certificate then
        options.create = checkedConnection()
        -- as luasocket wouldn't check where it goes (see HttpLogin.request, which does)
        options.redirect = false
    end
    local saved = http.PROXY
    http.PROXY = request.proxy
    local requested, ok, code, headers, status = pcall(http.request, options)
    http.PROXY = saved
    if not requested then
        LogUtil.warn("KOReader's HTTP raised an error rather than returning it:", tostring(ok))
        return nil, ok
    end
    -- as the only name it looks up then is the proxy's, which looks up the site's
    if not ok and request.proxy and CurlUtil.exitCodeFor(code) == 6 then
        return nil, "the proxy's name: " .. tostring(code)
    end
    -- (which luasocket has none of where a site answers without them, or not in time)
    return ok, code, headers or {}, status
end

return KoreaderHttp
