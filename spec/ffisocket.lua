-- TCP sockets over libc with LuaJIT's FFI, with what luasocket's socket.tcp() has that PeerConnection uses
-- (settimeout, connect, send, receive and close), and socket.select and socket.gettime as TorrentDownload uses them,
-- for the #torrent spec to reach a real seeder, as busted's LuaJIT has no luasocket; Linux only, as the constants
-- are Linux's; a socket that never waits (settimeout(0)) still waits to connect, as the seeders it's for are near

local ffi = require("ffi")

ffi.cdef([[
typedef unsigned int socklen_t;
struct ffisocket_timeval { long tv_sec; long tv_usec; };
struct ffisocket_timespec { long tv_sec; long tv_nsec; };
struct ffisocket_pollfd { int fd; short events; short revents; };
int poll(struct ffisocket_pollfd *fds, unsigned long nfds, int timeout);
int clock_gettime(int clock, struct ffisocket_timespec *ts);
struct ffisocket_addrinfo {
    int ai_flags; int ai_family; int ai_socktype; int ai_protocol;
    socklen_t ai_addrlen; void *ai_addr; char *ai_canonname; struct ffisocket_addrinfo *ai_next;
};
int socket(int domain, int type, int protocol);
int connect(int fd, const void *addr, socklen_t len);
int setsockopt(int fd, int level, int name, const void *value, socklen_t len);
long send(int fd, const void *buf, size_t n, int flags);
long recv(int fd, void *buf, size_t n, int flags);
int close(int fd);
int getaddrinfo(const char *node, const char *service, const struct ffisocket_addrinfo *hints,
    struct ffisocket_addrinfo **res);
void freeaddrinfo(struct ffisocket_addrinfo *res);
char *strerror(int errnum);
]])

local SOCK_STREAM, SOL_SOCKET, SO_RCVTIMEO, SO_SNDTIMEO = 1, 1, 20, 21
local MSG_NOSIGNAL, MSG_DONTWAIT = 0x4000, 0x40
local POLLIN, POLLOUT, CLOCK_MONOTONIC = 1, 4, 1
-- how long a socket that never waits waits to connect
local CONNECT_TIMEOUT = 5
local EAGAIN, EINTR, ECONNREFUSED = 11, 4, 111

local FFISocket = {}
FFISocket.__index = FFISocket

function FFISocket.tcp()
    return setmetatable({ fd = -1, timeout = 30 }, FFISocket)
end

-- wait at most seconds for each send or receive (and to connect), as luasocket's settimeout does
function FFISocket:settimeout(seconds)
    self.timeout = seconds or 30
    if self.fd >= 0 then
        local wait = self.timeout > 0 and self.timeout or CONNECT_TIMEOUT
        local timeval = ffi.new("struct ffisocket_timeval", math.floor(wait), (wait % 1) * 1000000)
        ffi.C.setsockopt(self.fd, SOL_SOCKET, SO_RCVTIMEO, timeval, ffi.sizeof(timeval))
        ffi.C.setsockopt(self.fd, SOL_SOCKET, SO_SNDTIMEO, timeval, ffi.sizeof(timeval))
    end
end

-- connect to host's port: 1, or nil and "connection refused", "timeout" or what else went wrong
function FFISocket:connect(host, port)
    local hints = ffi.new("struct ffisocket_addrinfo")
    hints.ai_socktype = SOCK_STREAM
    local found = ffi.new("struct ffisocket_addrinfo *[1]")
    if ffi.C.getaddrinfo(host, tostring(port), hints, found) ~= 0 then
        return nil, "host not found"
    end
    local info = found[0]
    self.fd = ffi.C.socket(info.ai_family, SOCK_STREAM, 0)
    self:settimeout(self.timeout)
    local ok = ffi.C.connect(self.fd, info.ai_addr, info.ai_addrlen) == 0
    local errno = ffi.errno()
    ffi.C.freeaddrinfo(info)
    if ok then
        return 1
    end
    return nil,
        errno == ECONNREFUSED and "connection refused" or errno == EAGAIN and "timeout" or ffi.string(
            ffi.C.strerror(errno)
        )
end

-- send data from byte i: its last byte sent, or nil, "timeout" or "closed", and the last byte sent
function FFISocket:send(data, i)
    i = i or 1
    while i <= #data do
        local flags = MSG_NOSIGNAL + (self.timeout == 0 and MSG_DONTWAIT or 0)
        local sent = tonumber(ffi.C.send(self.fd, ffi.cast("const char *", data) + i - 1, #data - i + 1, flags))
        if sent < 0 then
            local errno = ffi.errno()
            if errno ~= EINTR then
                return nil, errno == EAGAIN and "timeout" or "closed", i - 1
            end
        else
            i = i + sent
        end
    end
    return #data
end

-- n bytes, or nil, "timeout" or "closed", and those that arrived
function FFISocket:receive(n)
    local buffer = ffi.new("char[?]", n)
    local got = 0
    while got < n do
        local read = tonumber(ffi.C.recv(self.fd, buffer + got, n - got, self.timeout == 0 and MSG_DONTWAIT or 0))
        if read == 0 then
            return nil, "closed", ffi.string(buffer, got)
        elseif read < 0 then
            local errno = ffi.errno()
            if errno ~= EINTR then
                return nil, errno == EAGAIN and "timeout" or "closed", ffi.string(buffer, got)
            end
        else
            got = got + read
        end
    end
    return ffi.string(buffer, n)
end

function FFISocket:close()
    if self.fd >= 0 then
        ffi.C.close(self.fd)
        self.fd = -1
    end
end

-- the sockets of reading that can be read, and of writing that can be written to, waiting at most timeout seconds
function FFISocket.select(reading, writing, timeout)
    reading, writing = reading or {}, writing or {}
    local all = #reading + #writing
    local fds = ffi.new("struct ffisocket_pollfd[?]", math.max(all, 1))
    for i, sock in ipairs(reading) do
        fds[i - 1].fd, fds[i - 1].events = sock.fd, POLLIN
    end
    for i, sock in ipairs(writing) do
        fds[#reading + i - 1].fd, fds[#reading + i - 1].events = sock.fd, POLLOUT
    end
    ffi.C.poll(fds, all, math.floor((timeout or 0) * 1000))
    local readable, writable = {}, {}
    for i, sock in ipairs(reading) do
        if fds[i - 1].revents ~= 0 then
            table.insert(readable, sock)
        end
    end
    for i, sock in ipairs(writing) do
        if fds[#reading + i - 1].revents ~= 0 then
            table.insert(writable, sock)
        end
    end
    return readable, writable
end

-- seconds since some time, as luasocket's socket.gettime gives, though not since 1970
function FFISocket.gettime()
    local now = ffi.new("struct ffisocket_timespec")
    ffi.C.clock_gettime(CLOCK_MONOTONIC, now)
    return tonumber(now.tv_sec) + tonumber(now.tv_nsec) / 1e9
end

return FFISocket
