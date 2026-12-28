local JSON = require("json")
local HttpUtil = require("util.httputil")
local CurlUtil = require("util.curlutil")
local LogUtil = require("util.logutil")
local KindleFetchSettings = require("settings.settings")
local UrlApi = require("api.urlapi")
local Errors = require("util.errors")
local T = require("ffi/util").template
local _ = require("gettext")

-- the Z-Library account logged into, as only those logged in can search and download, using the API its own app uses
local ZlibAccount = {
    -- when Z-Library no longer accepts the account's key (see Errors)
    LOGGED_OUT_ERROR = Errors.LOGGED_OUT,
}

-- where it's logged in to, whose answers aren't logged, as they have the account's key and email in them
local LOGIN_PATH = "/eapi/user/login"

-- what went wrong with an address that was waited for in vain
local TIMED_OUT = CurlUtil.getErrorMeaning(28)

-- the account saved, whose key and email are never logged from then on, as Z-Library can say either back
local function savedAccount()
    local account = KindleFetchSettings:getZlibAccount()
    if account then
        LogUtil.hide(account.user_key)
        LogUtil.hide(account.email)
    end
    return account
end

function ZlibAccount:isLoggedIn()
    return savedAccount() ~= nil
end

-- the email of the account logged into, if there is one
function ZlibAccount:getEmail()
    local account = savedAccount()
    return account and account.email
end

-- the email to log in again with, once Z-Library has logged the account out (but not once it was here), or nil
function ZlibAccount:getEmailToLogIn()
    local email = self:getEmail() or KindleFetchSettings:getZlibEmail()
    LogUtil.hide(email)
    return email
end

-- what Z-Library's API answered, or nil and what went wrong, forgetting the account once Z-Library no longer accepts it
local function readAnswer(self, data, path, account)
    if data.success ~= 1 and data.success ~= true then
        local message = type(data.error) == "string" and data.error ~= "" and data.error or nil
        LogUtil.warn(
            "Z-Library answered",
            path,
            "with an error:",
            path == LOGIN_PATH and "not logged, as it may name the account" or message or "none given"
        )
        -- "Please login", once the key no longer logs into the account, or when it was logged out of (but not e.g. "Too
        -- many login attempts")
        if path ~= LOGIN_PATH and message and message:lower():find("please log%s?in") then
            -- (but not one logged into while waiting for this answer)
            local current = savedAccount()
            if account and current and current.user_key == account.user_key then
                KindleFetchSettings:setZlibAccount(nil)
                KindleFetchSettings:setZlibEmail(account.email)
            end
            return nil, self.LOGGED_OUT_ERROR
        end
        return nil, message and T(_("Z-Library says: %1"), message) or _("unexpected response from Z-Library")
    end
    return data
end

-- ask Z-Library's API at path, posting form if given, trying each address, then looking them up again if none answer
-- (with refresh, answer_err, what went wrong with the last that did, which says more than why another didn't, and
-- timed_out, those that did, by address, which aren't waited for again)
function ZlibAccount:request(path, form, refresh, answer_err, timed_out)
    local urls, urls_err = UrlApi:getZlibUrls(refresh)
    if not urls then
        return nil, urls_err ~= HttpUtil.CANCELLED and answer_err or UrlApi.explainLookupFailure(urls_err)
    end

    local account = savedAccount()
    local cookies = account and string.format("remix_userid=%s; remix_userkey=%s", account.user_id, account.user_key)
    local last_err
    -- addresses that didn't answer at all (maybe down, or the device offline), and how many couldn't be looked up
    local unanswered = {}
    local unresolved = 0
    local answered = false
    timed_out = timed_out or {}
    local to_try = {}
    for __, url in ipairs(urls) do
        if timed_out[url] then
            table.insert(unanswered, url)
            last_err = Errors.noAnswer("Z-Library", TIMED_OUT)
        else
            table.insert(to_try, url)
        end
    end
    -- what happened with the address tried last, said while the next is tried, so that it doesn't look stuck
    local before
    for index, url in ipairs(to_try) do
        local trying = T(_("Trying %1 (address %2 of %3)..."), LogUtil.site(url), index, #to_try)
        HttpUtil.sayStatus(before and before .. "\n" .. trying or trying)
        local body, err, status = HttpUtil.getBody(url .. path, {
            form = form,
            cookies = cookies or "",
            -- where one redirects to another, as nowhere else is to be sent the password or key
            trusted = urls,
        })
        -- called off, or not sent as it couldn't be safely, which says nothing about the addresses
        if err == HttpUtil.CANCELLED or Errors.isRefusal(err) then
            return nil, err
        end
        answered = answered or body ~= nil or status ~= nil

        -- it answers with what went wrong as JSON too, even with an error status
        local ok, data = false, nil
        if body then
            ok, data = pcall(JSON.decode, body)
        end
        if ok and type(data) == "table" then
            for __, unanswered_url in ipairs(unanswered) do
                UrlApi:restZlibUrl(unanswered_url)
            end
            UrlApi:preferZlibUrl(url)
            return readAnswer(self, data, path, account)
        end

        if body or status then
            -- it answered, but not as Z-Library's API does: e.g. an error page, or a site that's no longer Z-Library
            if body then
                LogUtil.warn(
                    "unexpected answer from",
                    LogUtil.site(url),
                    "to",
                    path .. ": HTTP",
                    status,
                    #body,
                    "bytes:",
                    path == LOGIN_PATH and "not logged, as the account's key may be in it" or LogUtil.excerpt(body)
                )
            end
            answer_err = status
                    and status >= 400
                    and T(_("Z-Library answered with an error (HTTP %1), try again later"), status)
                or _("unexpected response from Z-Library")
            before = status
                    and status >= 400
                    and T(_("%1 answered with an error (HTTP %2)."), LogUtil.site(url), status)
                or T(_("%1 answered with something other than Z-Library's API."), LogUtil.site(url))
            UrlApi:deleteZlibUrl(url)
        else
            table.insert(unanswered, url)
            timed_out[url] = err == TIMED_OUT or nil
            last_err = Errors.noAnswer("Z-Library", err)
            if err == HttpUtil.UNRESOLVED then
                unresolved = unresolved + 1
                before = T(_("%1 couldn't be found."), LogUtil.site(url))
            else
                before = T(_("%1 didn't answer."), LogUtil.site(url))
            end
        end
    end

    -- if another answered or they were just looked up, the silent ones may be down; else the device may be offline
    if answered or refresh then
        for __, url in ipairs(unanswered) do
            UrlApi:restZlibUrl(url)
        end
    end

    if not refresh then
        LogUtil.info("none of Z-Library's addresses answered, looking them up again")
        return self:request(path, form, true, answer_err, timed_out)
    end
    -- most addresses' names couldn't be looked up just after their list's was, so the network's likely blocking them
    -- (#55)
    if unresolved > #urls / 2 then
        LogUtil.warn("most of Z-Library's addresses' names couldn't be looked up, though their list's could be")
        return nil, Errors.ZLIB_UNFOUND
    end
    return nil, answer_err or last_err or _("Z-Library didn't answer")
end

-- log in with the email and password, keeping the user id and key Z-Library answers with, rather than the password
function ZlibAccount:login(email, password)
    LogUtil.hide(email)
    LogUtil.hide(password)
    local data, err = self:request(LOGIN_PATH, {
        { "email", email },
        { "password", password },
    })
    if not data then
        return false, err
    end

    local user = type(data.user) == "table" and data.user or {}
    local user_id, user_key = tonumber(user.id), user.remix_userkey
    LogUtil.hide(user_key)
    -- (as Z-Library writes it)
    LogUtil.hide(user.email)
    -- the key is sent to curl in a cookie, so it's only ever letters and digits
    if not (user_id and type(user_key) == "string" and user_key:find("^%w+$")) then
        LogUtil.warn("Z-Library's answer to logging in didn't say how to log in")
        return false, _("unexpected response from Z-Library")
    end
    local before = KindleFetchSettings:getZlibAccount()
    local saved, save_err = KindleFetchSettings:setZlibAccount({
        email = email,
        user_id = user_id,
        user_key = user_key,
    })
    if not saved then
        -- as it would be once KOReader is restarted
        KindleFetchSettings:setZlibAccount(before)
        return false, save_err
    end
    KindleFetchSettings:setZlibEmail(nil)
    LogUtil.info("logged in to Z-Library")
    return true
end

-- log out: true, or nil and why it couldn't be saved, so it would be logged in again once KOReader is restarted
function ZlibAccount:logout()
    local saved, err = KindleFetchSettings:setZlibAccount(nil)
    if not saved then
        return nil, err
    end
    KindleFetchSettings:setZlibEmail(nil)
    LogUtil.info("logged out of Z-Library")
    return true
end

return ZlibAccount
