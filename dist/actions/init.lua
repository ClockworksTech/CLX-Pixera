-- init: start receiving CLX with the module's current properties.
-- Opens the CLX port itself (no Udp module needed), joins the CLX multicast
-- group, starts the watchdog and timecode timers, and serves the waveform
-- web view on the Web Port.
if self.lockInit then
    return
end
self.lockInit = true
if self.isInit then
    self.uninit()
    self.lockInit = true
end
if self.helper == nil then
    require "pixcHelper"
    self.helper = createPixcHelper(pixc, self())
end
require "pixcNetwork"
local root = pixc.getRoot()
local api = Pixera or root.Pixera

self.clx = (function()
-- CLX for Pixera 0.3.0 (built from src/ by build.lua; don't edit)
local __modules, __loaded = {}, {}
local function require(name)
    if __loaded[name] == nil then __loaded[name] = __modules[name]() end
    return __loaded[name]
end
__modules["msgpack"] = function()
-- A MessagePack decoder in plain Lua, enough for CLX packets.
--
-- Written for any Lua from 5.1 up (Pixera doesn't document its version): no
-- bit operators, no string.unpack, no integer division. Numbers are built with
-- arithmetic, so 64-bit integers above 2^53 lose precision, which CLX never
-- needs.
--
-- decode(s [, pos]) returns value, nextPos, or nil, message on bad input.
-- Maps become tables keyed by their (string) keys; arrays become 1-based
-- tables with an `n` field; bin and str both become Lua strings; nil becomes
-- the NIL sentinel inside arrays so their length stays right.

local M = {}

M.NIL = setmetatable({}, { __tostring = function() return "msgpack.NIL" end })

local byte, sub = string.byte, string.sub
local floor = math.floor

local function need(s, pos, n)
    if pos + n - 1 > #s then
        error("truncated", 0)
    end
end

local function uint(s, pos, n)
    need(s, pos, n)
    local v = 0
    for i = 0, n - 1 do
        v = v * 256 + byte(s, pos + i)
    end
    return v
end

local function int(s, pos, n)
    local v = uint(s, pos, n)
    local half = 2 ^ (8 * n - 1)
    if v >= half then
        v = v - 2 * half
    end
    return v
end

local function float32(s, pos)
    need(s, pos, 4)
    local b1, b2, b3, b4 = byte(s, pos, pos + 3)
    local sign = b1 >= 128 and -1 or 1
    local exp = (b1 % 128) * 2 + floor(b2 / 128)
    local frac = ((b2 % 128) * 256 + b3) * 256 + b4
    if exp == 255 then
        if frac == 0 then return sign * math.huge end
        return 0 / 0
    elseif exp == 0 then
        return sign * frac * 2 ^ -149
    end
    return sign * (1 + frac / 2 ^ 23) * 2 ^ (exp - 127)
end

local function float64(s, pos)
    need(s, pos, 8)
    local b1, b2, b3, b4, b5, b6, b7, b8 = byte(s, pos, pos + 7)
    local sign = b1 >= 128 and -1 or 1
    local exp = (b1 % 128) * 16 + floor(b2 / 16)
    local frac = ((((((b2 % 16) * 256 + b3) * 256 + b4) * 256 + b5) * 256 + b6) * 256 + b7) * 256 + b8
    if exp == 2047 then
        if frac == 0 then return sign * math.huge end
        return 0 / 0
    elseif exp == 0 then
        return sign * frac * 2 ^ -1074
    end
    return sign * (1 + frac / 2 ^ 52) * 2 ^ (exp - 1023)
end

local value -- forward declaration

local function str(s, pos, n)
    need(s, pos, n)
    return sub(s, pos, pos + n - 1), pos + n
end

local function array(s, pos, n)
    local t = { n = n }
    for i = 1, n do
        local v
        v, pos = value(s, pos)
        if v == nil then v = M.NIL end
        t[i] = v
    end
    return t, pos
end

local function map(s, pos, n)
    local t = {}
    for _ = 1, n do
        local k, v
        k, pos = value(s, pos)
        v, pos = value(s, pos)
        if k ~= nil then
            t[k] = v
        end
    end
    return t, pos
end

local function ext(s, pos, n)
    need(s, pos, n + 1)
    return nil, pos + 1 + n -- type byte, then data; not used by CLX
end

value = function(s, pos)
    need(s, pos, 1)
    local b = byte(s, pos)
    pos = pos + 1
    if b < 0x80 then return b, pos end                              -- positive fixint
    if b < 0x90 then return map(s, pos, b - 0x80) end               -- fixmap
    if b < 0xa0 then return array(s, pos, b - 0x90) end             -- fixarray
    if b < 0xc0 then return str(s, pos, b - 0xa0) end               -- fixstr
    if b >= 0xe0 then return b - 0x100, pos end                      -- negative fixint
    if b == 0xc0 then return nil, pos end
    if b == 0xc2 then return false, pos end
    if b == 0xc3 then return true, pos end
    if b == 0xc4 then return str(s, pos + 1, uint(s, pos, 1)) end   -- bin 8
    if b == 0xc5 then return str(s, pos + 2, uint(s, pos, 2)) end   -- bin 16
    if b == 0xc6 then return str(s, pos + 4, uint(s, pos, 4)) end   -- bin 32
    if b == 0xc7 then return ext(s, pos + 1, uint(s, pos, 1)) end
    if b == 0xc8 then return ext(s, pos + 2, uint(s, pos, 2)) end
    if b == 0xc9 then return ext(s, pos + 4, uint(s, pos, 4)) end
    if b == 0xca then return float32(s, pos), pos + 4 end
    if b == 0xcb then return float64(s, pos), pos + 8 end
    if b == 0xcc then return uint(s, pos, 1), pos + 1 end
    if b == 0xcd then return uint(s, pos, 2), pos + 2 end
    if b == 0xce then return uint(s, pos, 4), pos + 4 end
    if b == 0xcf then return uint(s, pos, 8), pos + 8 end
    if b == 0xd0 then return int(s, pos, 1), pos + 1 end
    if b == 0xd1 then return int(s, pos, 2), pos + 2 end
    if b == 0xd2 then return int(s, pos, 4), pos + 4 end
    if b == 0xd3 then return int(s, pos, 8), pos + 8 end
    if b == 0xd4 then return ext(s, pos, 1) end                      -- fixext 1..16
    if b == 0xd5 then return ext(s, pos, 2) end
    if b == 0xd6 then return ext(s, pos, 4) end
    if b == 0xd7 then return ext(s, pos, 8) end
    if b == 0xd8 then return ext(s, pos, 16) end
    if b == 0xd9 then return str(s, pos + 1, uint(s, pos, 1)) end   -- str 8
    if b == 0xda then return str(s, pos + 2, uint(s, pos, 2)) end   -- str 16
    if b == 0xdb then return str(s, pos + 4, uint(s, pos, 4)) end   -- str 32
    if b == 0xdc then return array(s, pos + 2, uint(s, pos, 2)) end
    if b == 0xdd then return array(s, pos + 4, uint(s, pos, 4)) end
    if b == 0xde then return map(s, pos + 2, uint(s, pos, 2)) end
    if b == 0xdf then return map(s, pos + 4, uint(s, pos, 4)) end
    error(string.format("unknown type byte 0x%02x", b), 0)
end

function M.decode(s, pos)
    if type(s) ~= "string" then
        return nil, "not a string"
    end
    local ok, v, nextPos = pcall(value, s, pos or 1)
    if not ok then
        return nil, v
    end
    return v, nextPos
end

return M
end
__modules["md5"] = function()
-- MD5 (RFC 1321) in Lua 5.3 integer arithmetic. CLX names a track's
-- waveform by the lowercase hex MD5 of its title.

local M = {}

local K = {
    0xd76aa478, 0xe8c7b756, 0x242070db, 0xc1bdceee, 0xf57c0faf, 0x4787c62a, 0xa8304613, 0xfd469501,
    0x698098d8, 0x8b44f7af, 0xffff5bb1, 0x895cd7be, 0x6b901122, 0xfd987193, 0xa679438e, 0x49b40821,
    0xf61e2562, 0xc040b340, 0x265e5a51, 0xe9b6c7aa, 0xd62f105d, 0x02441453, 0xd8a1e681, 0xe7d3fbc8,
    0x21e1cde6, 0xc33707d6, 0xf4d50d87, 0x455a14ed, 0xa9e3e905, 0xfcefa3f8, 0x676f02d9, 0x8d2a4c8a,
    0xfffa3942, 0x8771f681, 0x6d9d6122, 0xfde5380c, 0xa4beea44, 0x4bdecfa9, 0xf6bb4b60, 0xbebfbc70,
    0x289b7ec6, 0xeaa127fa, 0xd4ef3085, 0x04881d05, 0xd9d4d039, 0xe6db99e5, 0x1fa27cf8, 0xc4ac5665,
    0xf4292244, 0x432aff97, 0xab9423a7, 0xfc93a039, 0x655b59c3, 0x8f0ccc92, 0xffeff47d, 0x85845dd1,
    0x6fa87e4f, 0xfe2ce6e0, 0xa3014314, 0x4e0811a1, 0xf7537e82, 0xbd3af235, 0x2ad7d2bb, 0xeb86d391,
}
local S = {
    7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
    5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
    4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
    6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
}
local MASK = 0xffffffff

local function rotl(x, n)
    return ((x << n) | (x >> (32 - n))) & MASK
end

function M.hex(input)
    local size = #input
    -- Padding: 0x80, zeros to 56 mod 64, then the bit length (little-endian).
    local msg = input .. "\x80" .. string.rep("\0", (55 - size) % 64) .. string.pack("<I8", size * 8)
    local a0, b0, c0, d0 = 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476
    local m = {}
    for block = 1, #msg, 64 do
        for i = 0, 15 do
            m[i] = string.unpack("<I4", msg, block + i * 4)
        end
        local A, B, C, D = a0, b0, c0, d0
        for i = 0, 63 do
            local f, g
            if i < 16 then
                f = (B & C) | (~B & D); g = i
            elseif i < 32 then
                f = (D & B) | (~D & C); g = (5 * i + 1) % 16
            elseif i < 48 then
                f = B ~ C ~ D; g = (3 * i + 5) % 16
            else
                f = C ~ (B | (~D & MASK)); g = (7 * i) % 16
            end
            f = f & MASK
            local nextB = (B + rotl((A + f + K[i + 1] + m[g]) & MASK, S[i + 1])) & MASK
            A, D, C, B = D, C, B, nextB
        end
        a0 = (a0 + A) & MASK
        b0 = (b0 + B) & MASK
        c0 = (c0 + C) & MASK
        d0 = (d0 + D) & MASK
    end
    local out = string.pack("<I4I4I4I4", a0, b0, c0, d0)
    return (out:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

return M
end
__modules["waveform"] = function()
-- Track waveforms for the web view: asking senders for them, rebuilding them
-- from 0x05 fragments, and checking the .rwf they carry. Ported from CLX-TD's
-- clx_waveform.cpp and clx_receiver.cpp, which follow the rules the Viewer
-- settled on.
--
-- A deck's Meta names its track; the track hash is the hex MD5 of the title.
-- Waveforms aren't broadcast: a receiver asks with [0x03, deck] sent to the
-- sender's port 7000, and the sender replies by unicast to the asker's CLX
-- port with a "waveform" transfer: fragments whose Data, joined in Order, is a
-- msgpack {Hash, Data = the .rwf file, Replace}.
--
-- Time here is a millisecond counter the module advances from its 100 ms
-- timer (Store:tick), so nothing depends on a Lua clock Pixera may not have.

local msgpack = require("msgpack")
local md5 = require("md5")

local M = {}

M.REQUEST = 0x03
M.REQUEST_PORT = 7000
M.MAX_REQUESTS = 5            -- per track, if the sender doesn't answer
M.REQUEST_INTERVAL_MS = 5000
M.MAX_WAVEFORMS = 16          -- kept in memory; those on a deck always stay
M.TRANSFER_TIMEOUT_MS = 30000
M.MAX_PAYLOAD_BYTES = 64 * 1024 * 1024
M.MAX_TRANSFERS = 32
M.MAX_DECKS = 6

-- ── Bytes ─────────────────────────────────────────────────────────────────

local function hex(s)
    return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

-- msgpack bin or str (a Lua string), or an array of small ints (how serde
-- writes [u8; 32] without serde_bytes: the Viewer's envelope Hash). nil for
-- anything else.
function M.bytes(v)
    if type(v) == "string" then
        return v
    end
    if type(v) == "table" then
        local n = v.n or #v
        local out = {}
        for i = 1, n do
            local b = v[i]
            if math.type(b) ~= "integer" or b < 0 or b > 255 then return nil end
            out[i] = string.char(b)
        end
        return table.concat(out)
    end
    return nil
end

function M.trackHash(title)
    if title == nil or title == "" then return "" end
    return md5.hex(title)
end

-- A Hash field as a track hash: 32 ASCII hex characters, lowercased. Trailing
-- NULs or spaces are tolerated. "" for anything else.
function M.normalizeHash(s)
    s = M.bytes(s)
    if s == nil then return "" end
    s = s:gsub("[\0 ]+$", "")
    if #s ~= 32 or s:find("[^0-9a-fA-F]") then return "" end
    return s:lower()
end

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local B64CHARS = {}
for i = 1, 64 do B64CHARS[i - 1] = B64:sub(i, i) end

function M.base64(s)
    local out, n = {}, 0
    local len = #s
    local whole = len - len % 3
    local CHUNK = 3 * 256
    for start = 1, whole, CHUNK do
        local stop = math.min(start + CHUNK - 1, whole)
        local b = { s:byte(start, stop) }
        local parts = {}
        for i = 1, #b, 3 do
            local v = (b[i] << 16) | (b[i + 1] << 8) | b[i + 2]
            parts[#parts + 1] = B64CHARS[v >> 18] .. B64CHARS[(v >> 12) & 63] .. B64CHARS[(v >> 6) & 63] .. B64CHARS[v & 63]
        end
        n = n + 1
        out[n] = table.concat(parts)
    end
    local rest = len - whole
    if rest == 1 then
        local v = s:byte(len) << 16
        out[n + 1] = B64CHARS[v >> 18] .. B64CHARS[(v >> 12) & 63] .. "=="
    elseif rest == 2 then
        local v = (s:byte(len - 1) << 16) | (s:byte(len) << 8)
        out[n + 1] = B64CHARS[v >> 18] .. B64CHARS[(v >> 12) & 63] .. B64CHARS[(v >> 6) & 63] .. "="
    end
    return table.concat(out)
end

-- ── Reassembly ────────────────────────────────────────────────────────────

-- Rebuilds payloads from fragments that may arrive out of order, repeated or
-- not at all. A fragment is { type, hash (bytes), total, order, totalPackets,
-- data } as clx.decode returns it.
local Reassembler = {}
Reassembler.__index = Reassembler

function M.Reassembler()
    return setmetatable({ transfers = {}, count = 0 }, Reassembler)
end

local function restart(t, total, expected, now)
    t.total = total
    t.expected = expected
    t.received = 0
    t.maxOrder = 0
    t.startedAt = now
    t.parts = {}
    t.partCount = 0
end

function Reassembler:drop(key)
    if self.transfers[key] then
        self.transfers[key] = nil
        self.count = self.count - 1
    end
end

function Reassembler:expire(now)
    for key, t in pairs(self.transfers) do
        if now - t.startedAt >= M.TRANSFER_TIMEOUT_MS then
            self:drop(key)
        end
    end
end

-- Returns the whole payload once the last missing fragment arrives.
-- `source` (the sender's address) keeps two senders apart.
function Reassembler:add(source, f, now)
    self:expire(now)
    if f.total > M.MAX_PAYLOAD_BYTES then return nil end
    if f.totalPackets ~= 0 and f.order >= f.totalPackets then return nil end

    -- Keyed on the hex form: senders disagree on what the envelope Hash holds.
    local key = tostring(source) .. "/" .. f.type .. "/" .. hex(f.hash or "")
    local t = self.transfers[key]
    if t == nil then
        if self.count >= M.MAX_TRANSFERS then
            local oldest
            for k, other in pairs(self.transfers) do
                if oldest == nil or other.startedAt < self.transfers[oldest].startedAt then oldest = k end
            end
            self:drop(oldest)
        end
        t = {}
        restart(t, f.total, f.totalPackets, now)
        self.transfers[key] = t
        self.count = self.count + 1
    end

    -- A retry after packet loss, or a Replace for the same hash, can land on
    -- what an earlier attempt left. Splicing the two would corrupt the
    -- payload, so anything that doesn't match starts over.
    local sameShape = f.total == t.total and (f.totalPackets == 0 or t.expected == 0 or f.totalPackets == t.expected)
    local stored = t.parts[f.order]
    if not sameShape or (stored ~= nil and stored ~= f.data) then
        restart(t, f.total, f.totalPackets, now)
    end
    if t.expected == 0 then t.expected = f.totalPackets end

    if t.parts[f.order] == nil then
        t.parts[f.order] = f.data
        t.partCount = t.partCount + 1
        t.received = t.received + #f.data
        if f.order > t.maxOrder then t.maxOrder = f.order end
        if t.received > M.MAX_PAYLOAD_BYTES then
            self:drop(key)
            return nil
        end
    end

    local complete
    if t.expected ~= 0 then
        complete = t.partCount == t.expected
    else
        complete = t.received == t.total and t.partCount == t.maxOrder + 1
    end
    if not complete then return nil end

    local out = {}
    for i = 0, t.maxOrder do out[i + 1] = t.parts[i] end
    self:drop(key)
    return table.concat(out)
end

-- ── .rwf ──────────────────────────────────────────────────────────────────

-- The reassembled payload: { hash, data = the .rwf, replace } or nil.
function M.decodePayload(payload)
    local p = msgpack.decode(payload, 1)
    if type(p) ~= "table" then return nil end
    local hash = M.normalizeHash(p.Hash)
    local data = M.bytes(p.Data)
    if hash == "" or data == nil then return nil end
    return { hash = hash, data = data, replace = p.Replace == true }
end

-- Checks an .rwf (little-endian int32 version, channels, sampleRate,
-- samplesPerPixel, bits, length; then int8 min/max peaks per channel per
-- pixel; then optionally "CLRS", int32 count, rgb bytes). Returns its header
-- fields, or nil and why. The browser draws it; Lua only vouches for it.
function M.parseRwf(data)
    if #data < 24 then return nil, "short" end
    local version, channels, sampleRate, samplesPerPixel, bits, length = string.unpack("<i4i4i4i4i4i4", data)
    if length <= 0 or length > 256 * 1024 * 1024 then return nil, "length" end
    if channels <= 0 or channels > 64 then return nil, "channels" end
    if bits ~= 8 then return nil, "bits" end
    if sampleRate <= 0 or samplesPerPixel <= 0 then return nil, "rate" end
    if length * channels * 2 > #data - 24 then return nil, "truncated" end
    return {
        version = version,
        channels = channels,
        sampleRate = sampleRate,
        samplesPerPixel = samplesPerPixel,
        length = length,
        duration = length * samplesPerPixel / sampleRate,
    }
end

-- ── Store ─────────────────────────────────────────────────────────────────

-- What the web view shows: every deck's track, position and waveform, for
-- decks 1-6 whatever the module's Decks property says.
local Store = {}
Store.__index = Store

function M.Store(enabled)
    return setmetatable({
        enabled = enabled ~= false, -- false: track decks but never ask for waveforms
        now = 0,
        decks = {},
        waveforms = {},  -- hash -> { hash, data, info, base64, at }
        count = 0,
        reassembler = M.Reassembler(),
        received = 0,
        rejected = 0,
    }, Store)
end

function Store:deck(n)
    local d = self.decks[n]
    if d == nil then
        d = { title = "", artist = "", hash = "", position = 0, length = 0, pitch = 1, playing = false,
            advances = 0, stalls = 0, last = nil, ord = nil, heardAt = -1, source = nil, requests = 0,
            nextRequest = 0 }
        self.decks[n] = d
    end
    return d
end

function Store:onMeta(p, source)
    if p.deck < 1 or p.deck > M.MAX_DECKS then return end
    local d = self:deck(p.deck)
    if source ~= nil then d.source = source end
    d.title = p.title
    d.artist = p.artist or ""
    local hash = M.trackHash(p.title)
    if hash ~= d.hash then
        d.hash = hash
        d.requests = 0
        d.nextRequest = self.now
    end
end

-- Playing is inferred as in the engine: two forward steps start it, 8 packets
-- without one (or half a second of silence, in tick) stop it.
function Store:onDeck(p)
    if p.deck < 1 or p.deck > M.MAX_DECKS then return end
    local d = self:deck(p.deck)
    if p.ord ~= nil and p.ord == d.ord then return end
    d.ord = p.ord
    d.heardAt = self.now
    if d.last ~= nil then
        if p.position > d.last + 1e-6 then
            d.stalls = 0
            d.advances = d.advances + 1
            if d.advances >= 2 then d.playing = true end
        elseif p.position < d.last - 1e-6 then
            d.advances = 0
        else
            d.stalls = d.stalls + 1
            if d.stalls >= 8 then
                d.playing = false
                d.advances = 0
            end
        end
    end
    d.last = p.position
    d.position = p.position
    d.length = p.length or 0
    d.pitch = type(p.pitch) == "number" and p.pitch or 1
end

function Store:onFragment(source, f)
    if f.type ~= "waveform" then return end
    local payload = self.reassembler:add(source, f, self.now)
    if payload == nil then return end
    local w = M.decodePayload(payload)
    if w == nil then
        self.rejected = self.rejected + 1
        return
    end
    -- A later or duplicate transmission doesn't replace a waveform we have,
    -- unless the sender says it does.
    if self.waveforms[w.hash] and not w.replace then return end
    local info = M.parseRwf(w.data)
    if info == nil then
        self.rejected = self.rejected + 1
        return
    end
    if self.waveforms[w.hash] == nil then self.count = self.count + 1 end
    self.received = self.received + 1
    self.waveforms[w.hash] = { hash = w.hash, data = w.data, info = info, at = self.now }
    self:evict(w.hash)
end

-- Keeps the waveforms on a deck; forgets the oldest others past the limit.
function Store:evict(keep)
    while self.count > M.MAX_WAVEFORMS do
        local onDeck = {}
        for _, d in pairs(self.decks) do onDeck[d.hash] = true end
        local oldest
        for hash, w in pairs(self.waveforms) do
            if hash ~= keep and not onDeck[hash] and (oldest == nil or w.at < self.waveforms[oldest].at) then
                oldest = hash
            end
        end
        if oldest == nil then return end
        self.waveforms[oldest] = nil
        self.count = self.count - 1
    end
end

-- The waveform as base64 text (computed once), or nil.
function Store:base64(hash)
    local w = self.waveforms[hash]
    if w == nil then return nil end
    if w.base64 == nil then w.base64 = M.base64(w.data) end
    return w.base64
end

-- Advance the clock. Returns the waveform requests to send now, as a list of
-- { ip, deck, packet }.
function Store:tick(ms)
    self.now = self.now + (ms or 100)
    self.reassembler:expire(self.now)
    local out = {}
    for n, d in pairs(self.decks) do
        if d.playing and d.heardAt >= 0 and self.now - d.heardAt >= 500 then
            d.playing = false
            d.advances = 0
        end
        if self.enabled and d.hash ~= "" and d.source ~= nil and self.waveforms[d.hash] == nil
            and d.requests < M.MAX_REQUESTS and self.now >= d.nextRequest then
            d.requests = d.requests + 1
            d.nextRequest = self.now + M.REQUEST_INTERVAL_MS
            out[#out + 1] = { ip = d.source, deck = n, packet = string.char(M.REQUEST, n) }
        end
    end
    return out
end

-- Ask again for every deck's waveform that is still missing.
function Store:retry()
    for _, d in pairs(self.decks) do
        d.requests = 0
        d.nextRequest = self.now
    end
end

return M
end
__modules["clx"] = function()
-- CLX packet decoding: the first byte says what the packet is, the rest is a
-- MessagePack map. Only what driving timelines and the waveform view need is
-- decoded; everything else (beat grids, cues, events) is recognised and skipped.

local msgpack = require("msgpack")
local waveform = require("waveform")

local M = {}

M.CONTROL = 0x00
M.DECK = 0x01
M.META = 0x02
M.EVENT = 0x04
M.DATA = 0x05
M.JOIN = 0x09

M.WAVEFORM = "waveform"

-- Senders with multicast on mirror every packet here; the Viewer sends its
-- leader packets only here.
M.MULTICAST_GROUP = "239.0.0.1"

-- The one-byte join packet. Sent to a sender's port 7000, it makes the sender
-- resend every deck's title right away instead of at its next repeat.
M.JOIN_PACKET = string.char(M.JOIN)

local function num(v)
    return type(v) == "number" and v or 0
end

local function text(v)
    return type(v) == "string" and v or ""
end

-- Decodes one UDP payload. Returns a table with a `kind` field
-- ("deck", "meta", "leader", "control", "fragment") or nil, reason for
-- anything not used.
function M.decode(payload)
    if type(payload) ~= "string" or #payload < 2 then
        return nil, "empty"
    end
    local kind = payload:byte(1)
    if kind == M.DECK then
        local p, err = msgpack.decode(payload, 2)
        if type(p) ~= "table" then return nil, err or "deck: not a map" end
        return {
            kind = "deck",
            deck = num(p.Deck),
            position = num(p.Position),  -- seconds
            length = num(p.Length),      -- seconds
            pitch = p.Pitch,             -- 1.0 = no change; nil when not sent
            bpm = num(p.BPM),
            ord = p.Ord,                 -- sequence byte, nil from senders without it
        }
    elseif kind == M.META then
        local p, err = msgpack.decode(payload, 2)
        if type(p) ~= "table" then return nil, err or "meta: not a map" end
        return {
            kind = "meta",
            deck = num(p.Deck),
            title = text(p.Title),
            artist = text(p.Artist),
        }
    elseif kind == M.CONTROL then
        local p, err = msgpack.decode(payload, 2)
        if type(p) ~= "table" then return nil, err or "control: not a map" end
        return { kind = "control", appState = text(p.AppState) }
    elseif kind == M.DATA then
        -- A ClxDataPacket envelope. Leader packets are one fragment whose Data
        -- is the msgpack ClxLeaderDataPacket. Waveforms come as fragments the
        -- waveform store rebuilds; beat grids and cues aren't used.
        local p, err = msgpack.decode(payload, 2)
        if type(p) ~= "table" then return nil, err or "data: not a map" end
        if type(p.Type) ~= "string" or type(p.Data) ~= "string" then
            return nil, "data: " .. tostring(p.Type)
        end
        if p.Type == M.WAVEFORM then
            -- One fragment of a waveform transfer (see waveform.lua).
            return {
                kind = "fragment",
                type = p.Type,
                hash = waveform.bytes(p.Hash) or "",
                total = math.tointeger(p.Total) or 0,
                order = math.tointeger(p.Order) or 0,
                totalPackets = math.tointeger(p.TotalPackets) or 0,
                data = p.Data,
            }
        end
        if p.Type ~= "leader" then
            return nil, "data: " .. p.Type
        end
        local l, lerr = msgpack.decode(p.Data, 1)
        if type(l) ~= "table" then return nil, lerr or "leader: not a map" end
        return {
            kind = "leader",
            deck = num(l.LiveDeck),       -- 1-based, 0 when no deck is live
            position = num(l.Position),   -- show time in seconds
            project = text(l.Project),
        }
    end
    return nil, string.format("type 0x%02x", kind)
end

return M
end
__modules["engine"] = function()
-- Turns CLX deck, metadata and leader packets into Pixera timeline commands.
--
-- The engine never calls Pixera directly. It talks to an adapter `px`
-- (src/pixera.lua inside Pixera, a fake in the tests) with
--   findTimeline(name)       -> timeline, key   (nil when there is none)
--   findCue(timeline, name)  -> cue time in frames, or nil
--   fps(tl) / time(tl)       -> frames per second / current time in frames
--   setTime(tl, frames), transport(tl, 1 play | 2 pause | 3 stop), speed(tl, x)
--   timecode(h, m, s, f, elapsed, running, freshMode, token, format) -> number
--   log(message)
--
-- Modes:
--   "leader"   The Viewer's leader packet: the live deck's position plus the
--              set list's offsets, the show time the Viewer also sends as LTC.
--              Output either to Pixera's timecode input (so every timeline set
--              to receive timecode chases it with Pixera's own smoothing) or
--              straight to one timeline.
--   "timeline" Each deck drives the timeline named like its track title.
--   "cue"      One show timeline; the live deck's track jumps to the cue named
--              like its title and runs from there, offset by the deck position.
--
-- A deck has no play/pause flag on the wire, so playing is inferred from its
-- position moving (Motion), and a deck that goes silent counts as stopped
-- (watchdog). Followed timelines run on Pixera's own clock while the deck plays;
-- the engine only re-seeks when they drift past the tolerance.
--
-- Alongside, `waves` (waveform.lua) keeps what the web view shows: every
-- deck's track, position and waveform.

local clx = require("clx")
local waveform = require("waveform")

local M = {}

M.PLAY, M.PAUSE, M.STOP = 1, 2, 3

-- Pixera's timecode format codes, as its ArtnetTimecodeIn module sends them.
M.TIMECODE_FORMATS = {
    ["24"] = { code = 1, fps = 24, rate = 24 },
    ["25"] = { code = 2, fps = 25, rate = 25 },
    ["29.97 df"] = { code = 3, fps = 30, rate = 30000 / 1001, drop = true },
    ["29.97"] = { code = 3, fps = 30, rate = 30000 / 1001, drop = true },
    ["30"] = { code = 5, fps = 30, rate = 30 },
}

M.defaults = {
    mode = "timeline",
    leaderOutput = "timecode", -- or "timeline"
    timecodeFormat = M.TIMECODE_FORMATS["30"],
    leaderTimeline = "CLX Leader",
    showTimeline = "CLX Show",
    decks = { true, true, true, true, true, true },
    liveDeckOnly = false,
    offsetFrames = 0,
    toleranceSeconds = 0.1,
    followPitch = true,
    onTrackChange = "stop", -- or "pause"
    checkEvery = 6,         -- packets between drift checks (deck packets come at ~60 Hz)
    silentChecks = 4,       -- watchdog ticks (100 ms) without packets before a source counts as stopped
    verbose = false,
    webPort = 3651,         -- the waveform web view; 0 turns it off
}

-- ── Play state from position ──────────────────────────────────────────────

-- Two forward steps start playback; `stallLimit` packets in a row without one
-- stop it. A duplicate packet (unicast plus its multicast mirror) neither
-- starts nor stops anything, and a single jump while stopped (a seek) doesn't
-- count as playing.
local Motion = {}
Motion.__index = Motion

function Motion.new(stallLimit)
    return setmetatable({ last = nil, advances = 0, stalls = 0, playing = false, stallLimit = stallLimit }, Motion)
end

-- Returns true when the playing state changed.
function Motion:update(position)
    local was = self.playing
    if self.last ~= nil then
        if position > self.last + 1e-6 then
            self.stalls = 0
            self.advances = self.advances + 1
            if self.advances >= 2 then
                self.playing = true
            end
        elseif position < self.last - 1e-6 then
            self.advances = 0 -- jumped back: a seek or a loop
        else
            self.stalls = self.stalls + 1
            if self.stalls >= self.stallLimit then
                self.playing = false
                self.advances = 0
            end
        end
    end
    self.last = position
    return self.playing ~= was
end

function Motion:stop()
    self.playing = false
    self.advances = 0
end

M.Motion = Motion

-- ── Seconds to timecode ───────────────────────────────────────────────────

-- Returns hours, minutes, seconds, frames for `seconds` in `format`, with
-- 29.97 drop-frame labels (frames 0 and 1 skipped each minute except every
-- tenth).
function M.toTimecode(seconds, format)
    if seconds < 0 then seconds = 0 end
    local n = math.floor(seconds * format.rate + 1e-6)
    local fps = format.fps
    if format.drop then
        local perTen = 17982 -- frames in ten minutes at 29.97
        local d, r = math.floor(n / perTen), n % perTen
        local add = 18 * d
        if r >= 2 then
            add = add + 2 * math.floor((r - 2) / 1798)
        end
        n = n + add
    end
    local f = n % fps
    local s = math.floor(n / fps) % 60
    local m = math.floor(n / (fps * 60)) % 60
    local h = math.floor(n / (fps * 3600)) % 24
    return h, m, s, f
end

-- ── Pixera's timecode input ───────────────────────────────────────────────

-- Pixera takes external timecode in Compound.setTimecodeInput and chases it in
-- every timeline whose timecode mode is Receive. Its protocol, from Pixera's
-- ArtnetTimecodeIn module and pixcTimecode.lua:
--   freshMode 1   playback starts: send now; Pixera returns the fresh-start
--                 time, which goes back as `elapsed` on later calls
--   freshMode 2   playback stopped, timecode jumped or the source was lost
--   freshMode 0   steady state, re-sent once a second
--   token         goes up on every start, stop and jump
--   -1 returned   not taken: a fresh start is retried on the next send; in the
--                 steady state it turns into a stop
local TimecodeOut = {}
TimecodeOut.__index = TimecodeOut

function TimecodeOut.new(engine)
    return setmetatable({ engine = engine, running = false, freshMode = nil, token = 0, elapsed = 0,
        tc = nil, lastPosition = nil, sends = 0 }, TimecodeOut)
end

function TimecodeOut:send()
    if self.tc == nil or self.freshMode == nil then return end
    local e = self.engine
    local tc = self.tc
    self.sends = self.sends + 1
    local r = e.px.timecode(tc[1], tc[2], tc[3], tc[4], self.elapsed, self.running, self.freshMode, self.token,
        e.settings.timecodeFormat.code)
    if r == nil then return end
    if self.freshMode == 1 or self.freshMode == 2 then
        self.elapsed = self.freshMode == 1 and r or 0
        if r == -1 then return end
        self.freshMode = 0
    elseif r == -1 then
        self.freshMode = 2
    end
end

function TimecodeOut:state(running, freshMode, why)
    self.running = running
    self.freshMode = freshMode
    self.token = self.token + 1
    self.engine:note(string.format("timecode %s %02d:%02d:%02d:%02d (%s)", running and "start" or "stop",
        self.tc[1], self.tc[2], self.tc[3], self.tc[4], why))
    self:send()
end

-- A leader update: `seconds` of show time (offset already applied), playing.
function TimecodeOut:update(seconds, playing)
    local h, m, s, f = M.toTimecode(seconds, self.engine.settings.timecodeFormat)
    self.tc = { h, m, s, f }
    local last = self.lastPosition
    self.lastPosition = seconds
    if self.freshMode == nil then
        self.freshMode = 0
    end
    if self.running and last ~= nil and (seconds < last - 0.05 or seconds > last + 1.0) then
        -- A jump (new live deck, needle drop): stop, then start fresh from the
        -- new time on the next update, as ArtnetTimecodeIn does.
        self:state(false, 2, "jump")
        return
    end
    if playing and not self.running then
        self:state(true, 1, "play")
    elseif not playing and self.running then
        self:state(false, 2, "stop")
    end
end

function TimecodeOut:stop(why)
    if self.running then
        self:state(false, 2, why)
    end
end

-- ── A timeline that follows a position ────────────────────────────────────

local Follower = {}
Follower.__index = Follower

function Follower.new(engine, tl, key, label)
    local fps = engine.px.fps(tl)
    if type(fps) ~= "number" or fps <= 0 then
        fps = 30
    end
    return setmetatable({
        engine = engine,
        tl = tl,
        key = key,
        label = label,
        fps = fps,
        base = 0,        -- frames added to the position (a cue's time)
        mode = nil,      -- the transport mode last set, nil = not driven yet
        speed = 1,
        lastSet = nil,
        sinceCheck = 0,
    }, Follower)
end

function Follower:target(seconds)
    return self.base + self.engine.settings.offsetFrames + math.floor(seconds * self.fps + 0.5)
end

function Follower:follow(seconds, playing, pitch)
    local px, s = self.engine.px, self.engine.settings
    local target = self:target(seconds)
    if playing then
        if s.followPitch and type(pitch) == "number" and pitch > 0 and math.abs(pitch - self.speed) > 0.0005 then
            px.speed(self.tl, pitch)
            self.speed = pitch
        end
        if self.mode ~= M.PLAY then
            px.setTime(self.tl, target)
            px.transport(self.tl, M.PLAY)
            self.mode = M.PLAY
            self.lastSet = target
            self.sinceCheck = 0
            self.engine:note(self.label .. ": play from frame " .. target)
            return
        end
        self.sinceCheck = self.sinceCheck + 1
        if self.sinceCheck >= s.checkEvery then
            self.sinceCheck = 0
            local now = px.time(self.tl)
            if type(now) == "number" and math.abs(now - target) > s.toleranceSeconds * self.fps then
                px.setTime(self.tl, target)
                self.lastSet = target
                self.engine:note(self.label .. ": resync " .. math.floor(now + 0.5) .. " -> " .. target)
            end
        end
    else
        if self.mode ~= M.PAUSE then
            px.transport(self.tl, M.PAUSE)
            px.setTime(self.tl, target)
            self.mode = M.PAUSE
            self.lastSet = target
            self.engine:note(self.label .. ": pause at frame " .. target)
        elseif target ~= self.lastSet then
            -- Scrubbing or a jump while stopped.
            px.setTime(self.tl, target)
            self.lastSet = target
        end
    end
end

-- Pauses wherever the timeline is, without seeking.
function Follower:hold()
    if self.mode ~= M.PAUSE then
        self.engine.px.transport(self.tl, M.PAUSE)
        self.mode = M.PAUSE
        self.engine:note(self.label .. ": hold")
    end
end

-- Stops driving the timeline, leaving it stopped or paused.
function Follower:release(how)
    local px = self.engine.px
    px.transport(self.tl, how == "pause" and M.PAUSE or M.STOP)
    if self.speed ~= 1 then
        px.speed(self.tl, 1)
        self.speed = 1
    end
    self.mode = nil
    self.engine:note(self.label .. ": released (" .. (how == "pause" and "paused" or "stopped") .. ")")
end

-- ── Engine ────────────────────────────────────────────────────────────────

local Engine = {}
Engine.__index = Engine

function M.new(px, settings)
    local s = {}
    for k, v in pairs(M.defaults) do s[k] = v end
    for k, v in pairs(settings or {}) do s[k] = v end
    local e = setmetatable({
        px = px,
        settings = s,
        decks = {},
        leader = { seen = false, deck = 0, position = 0, motion = Motion.new(30), silent = 0, heard = false },
        lastStarted = 0,
        followers = {},   -- mode "timeline": deck -> Follower
        show = nil,       -- modes "leader" (timeline output) and "cue": the one Follower
        showTitle = nil,  -- mode "cue": the track whose cue `show` is based on
        showDeck = nil,   -- mode "cue": and the deck it was on
        missing = {},     -- names already reported as not found
        packets = 0,
        ignored = 0,
    }, Engine)
    e.waves = waveform.Store(s.webPort > 0)
    e.timecode = TimecodeOut.new(e)
    return e
end

function Engine:note(message)
    if self.settings.verbose then
        self.px.log("CLX: " .. message)
    end
end

-- Logs once per name until a rescan, so a repeating miss doesn't flood the log.
function Engine:warnMissing(what)
    if not self.missing[what] then
        self.missing[what] = true
        self.px.log("CLX: " .. what)
    end
end

function Engine:deck(n)
    local d = self.decks[n]
    if not d then
        d = { title = "", position = 0, pitch = nil, motion = Motion.new(8), ord = nil, seen = false,
            heard = false, silent = 0 }
        self.decks[n] = d
    end
    return d
end

-- The deck the show follows: the leader's live deck when a Viewer sends one,
-- otherwise the deck that most recently started playing.
function Engine:liveDeck()
    if self.leader.seen and self.leader.deck > 0 then
        return self.leader.deck
    end
    return self.lastStarted
end

-- Feed one UDP payload from `source` (the sender's IP, nil when unknown).
-- Returns the decoded packet, or nil.
function Engine:packet(payload, source)
    local p = clx.decode(payload)
    if not p then
        self.ignored = self.ignored + 1
        return nil
    end
    self.packets = self.packets + 1
    if p.kind == "deck" then
        self.waves:onDeck(p)
        self:onDeck(p)
    elseif p.kind == "fragment" then
        self.waves:onFragment(source or "", p)
    elseif p.kind == "meta" then
        self.waves:onMeta(p, source)
        self:onMeta(p)
    elseif p.kind == "leader" then
        self:onLeader(p)
    end
    return p
end

function Engine:accepts(n)
    return n >= 1 and self.settings.decks[n] == true
end

function Engine:onMeta(p)
    if not self:accepts(p.deck) then return end
    local d = self:deck(p.deck)
    local changed = d.title ~= p.title
    d.title = p.title
    if self.settings.mode == "timeline" then
        if changed then
            self:unbindDeck(p.deck)
        end
        if not self.followers[p.deck] then
            self:bindDeck(p.deck)
        end
    end
end

function Engine:bindDeck(n)
    local title = self.decks[n].title
    if title == "" then return end
    local tl, key = self.px.findTimeline(title)
    if not tl then
        self:warnMissing("no timeline named \"" .. title .. "\" (deck " .. n .. ")")
        return
    end
    for other, f in pairs(self.followers) do
        if f.key == key then
            self:warnMissing("deck " .. n .. " has \"" .. title .. "\" too; its timeline stays with deck " .. other)
            return
        end
    end
    self.followers[n] = Follower.new(self, tl, key, "deck " .. n .. " \"" .. title .. "\"")
    self.px.log("CLX: deck " .. n .. " drives timeline \"" .. title .. "\"")
end

function Engine:unbindDeck(n)
    local f = self.followers[n]
    if f then
        self.followers[n] = nil
        f:release(self.settings.onTrackChange)
    end
end

-- Apply deck `n`'s current state to whatever it drives.
function Engine:applyDeck(n)
    local d = self.decks[n]
    local mode = self.settings.mode
    if mode == "timeline" then
        local f = self.followers[n]
        if f then
            local driving = not self.settings.liveDeckOnly or n == self:liveDeck()
            f:follow(d.position, d.motion.playing and driving, d.pitch)
        end
    elseif mode == "cue" then
        if n == self:liveDeck() then
            self:followCue(n)
        end
    end
end

function Engine:onDeck(p)
    if not self:accepts(p.deck) then return end
    local d = self:deck(p.deck)
    if p.ord ~= nil and p.ord == d.ord then
        return -- the same packet again (unicast and its multicast mirror)
    end
    d.ord = p.ord
    d.seen = true
    d.heard = true
    d.position = p.position
    d.pitch = p.pitch
    if d.motion:update(p.position) and d.motion.playing then
        self.lastStarted = p.deck
    end
    self:applyDeck(p.deck)
end

function Engine:showTimeline(name)
    if self.show and self.show.name == name then
        return self.show
    end
    local tl, key = self.px.findTimeline(name)
    if not tl then
        self:warnMissing("no timeline named \"" .. name .. "\"")
        return nil
    end
    self.show = Follower.new(self, tl, key, "\"" .. name .. "\"")
    self.show.name = name
    return self.show
end

function Engine:followCue(n)
    local show = self:showTimeline(self.settings.showTimeline)
    if not show then return end
    local d = self.decks[n]
    if self.showTitle ~= d.title or self.showDeck ~= n then
        local frames = d.title ~= "" and self.px.findCue(show.tl, d.title) or nil
        if not frames then
            if d.title ~= "" then
                self:warnMissing("no cue named \"" .. d.title .. "\" in \"" .. show.name .. "\"")
            end
            show:hold()
            return
        end
        self.showTitle = d.title
        self.showDeck = n
        show.base = frames
        show.mode = nil -- seek to the new cue
        show.label = "\"" .. show.name .. "\" cue \"" .. d.title .. "\""
    end
    show:follow(d.position, d.motion.playing, d.pitch)
end

-- Whether the leader's show time is moving. The live deck's own packets tell
-- play from stop best; the leader's position is the fallback when this module
-- doesn't hear the decks.
function Engine:leaderPlaying()
    local l = self.leader
    if l.deck == 0 then
        return false
    end
    local d = self.decks[l.deck]
    if d and d.seen then
        return d.motion.playing
    end
    return l.motion.playing
end

function Engine:applyLeader()
    local l = self.leader
    local s = self.settings
    if s.leaderOutput == "timecode" then
        local fps = s.timecodeFormat.rate
        self.timecode:update(l.position + s.offsetFrames / fps, self:leaderPlaying())
    else
        local show = self:showTimeline(s.leaderTimeline)
        if show then
            local d = self.decks[l.deck]
            show:follow(l.position, self:leaderPlaying(), d and d.pitch)
        end
    end
end

function Engine:onLeader(p)
    local l = self.leader
    local liveChanged = l.deck ~= p.deck
    l.seen = true
    l.heard = true
    l.deck = p.deck
    l.position = p.position
    l.motion:update(p.position)
    local mode = self.settings.mode
    if mode == "leader" then
        self:applyLeader()
    elseif liveChanged and self.decks[p.deck] and self.decks[p.deck].seen then
        -- Switch to the new live deck now, from what it last sent.
        if mode == "cue" then
            self:followCue(p.deck)
        elseif mode == "timeline" and self.settings.liveDeckOnly then
            for n in pairs(self.followers) do
                self:applyDeck(n)
            end
        end
    end
end

-- Every 100 ms: a source that has gone quiet for `silentChecks` ticks counts
-- as stopped, so a sender that quits or a cable pulled doesn't leave
-- timelines running.
function Engine:watchdog()
    local limit = self.settings.silentChecks
    for n, d in pairs(self.decks) do
        if d.heard then
            d.heard = false
            d.silent = 0
        else
            d.silent = d.silent + 1
            if d.silent == limit and d.motion.playing then
                d.motion:stop()
                self:note("deck " .. n .. " went quiet")
                self:applyDeck(n)
            end
        end
    end
    local l = self.leader
    if l.heard then
        l.heard = false
        l.silent = 0
    elseif l.seen then
        l.silent = l.silent + 1
        if l.silent == limit and self.settings.mode == "leader" then
            l.motion:stop()
            self:note("leader went quiet")
            if self.settings.leaderOutput == "timecode" then
                self.timecode:stop("lost")
            elseif self.show then
                self.show:hold()
            end
        end
    end
end

-- Every second: re-send the timecode state, as Pixera's own timecode modules do.
function Engine:tick()
    if self.settings.mode == "leader" and self.settings.leaderOutput == "timecode" then
        self.timecode:send()
    end
end

-- Forget every timeline and cue lookup, e.g. after renaming timelines.
function Engine:rescan()
    for n in pairs(self.followers) do
        self.followers[n] = nil
    end
    self.show = nil
    self.showTitle = nil
    self.showDeck = nil
    self.missing = {}
    if self.settings.mode == "timeline" then
        for n in pairs(self.decks) do
            if self:accepts(n) then
                self:bindDeck(n)
            end
        end
    end
end

-- Stop driving everything (on uninit).
function Engine:release()
    for n in pairs(self.followers) do
        self:unbindDeck(n)
    end
    if self.show then
        self.show:release("pause")
        self.show = nil
    end
    self.timecode:stop("uninit")
end

function Engine:status()
    local s = self.settings
    local mode = s.mode
    if mode == "leader" then
        mode = mode .. " -> " .. (s.leaderOutput == "timecode" and "timecode input" or ("timeline \"" .. s.leaderTimeline .. "\""))
    end
    local lines = { "mode " .. mode .. ", " .. self.packets .. " packets, " .. self.ignored .. " ignored" }
    if self.leader.seen then
        lines[#lines + 1] = string.format("leader: deck %d at %.2f s %s", self.leader.deck, self.leader.position,
            self:leaderPlaying() and "playing" or "stopped")
    end
    local tc = self.timecode
    if tc.tc then
        lines[#lines + 1] = string.format("timecode %02d:%02d:%02d:%02d %s, sent %d times", tc.tc[1], tc.tc[2], tc.tc[3],
            tc.tc[4], tc.running and "running" or "stopped", tc.sends)
    end
    for n = 1, 6 do
        local d = self.decks[n]
        if d then
            local f = self.followers[n]
            lines[#lines + 1] = string.format("deck %d: \"%s\" %.2f s %s%s", n, d.title, d.position,
                d.motion.playing and "playing" or "stopped",
                f and (" -> timeline \"" .. d.title .. "\"") or "")
        end
    end
    if self.show then
        lines[#lines + 1] = "following: " .. self.show.label
    end
    local w = self.waves
    if s.webPort > 0 then
        local missing = {}
        for n = 1, 6 do
            local d = w.decks[n]
            if d and d.hash ~= "" and not w.waveforms[d.hash] then missing[#missing + 1] = tostring(n) end
        end
        lines[#lines + 1] = string.format("waveforms: %d received, %d held%s", w.received, w.count,
            #missing > 0 and (", waiting for deck " .. table.concat(missing, ", ")) or "")
    end
    return table.concat(lines, "\n")
end

-- Settings from Pixera's module properties, which may arrive as strings.
function M.settingsFromProperties(get)
    local function str(v, default)
        if v == nil or v == "" then return default end
        return tostring(v)
    end
    local function bool(v, default)
        if v == nil or v == "" then return default end
        if type(v) == "boolean" then return v end
        v = tostring(v):lower()
        return v == "true" or v == "1" or v == "yes" or v == "on"
    end
    local function number(v, default)
        local n = tonumber(v)
        if n == nil then return default end
        return n
    end
    local d = M.defaults
    local modes = { ["leader"] = "leader", ["timeline per track"] = "timeline", ["timeline"] = "timeline",
        ["cue per track"] = "cue", ["cue"] = "cue" }
    local mode = modes[str(get("Mode"), ""):lower()] or d.mode
    local decks = {}
    for n in str(get("Decks"), "1,2,3,4,5,6"):gmatch("%d+") do
        decks[tonumber(n)] = true
    end
    local output = str(get("Leader Output"), ""):lower() == "timeline" and "timeline" or "timecode"
    local format = M.TIMECODE_FORMATS[str(get("Timecode FPS"), "30"):lower():gsub("%s+", " ")]
        or M.TIMECODE_FORMATS[str(get("Timecode FPS"), "30"):lower():gsub("[^%d.]", "")]
        or d.timecodeFormat
    return {
        mode = mode,
        leaderOutput = output,
        timecodeFormat = format,
        leaderTimeline = str(get("Leader Timeline"), d.leaderTimeline),
        showTimeline = str(get("Show Timeline"), d.showTimeline),
        decks = decks,
        liveDeckOnly = bool(get("Live Deck Only"), d.liveDeckOnly),
        offsetFrames = number(get("Offset Frames"), d.offsetFrames),
        toleranceSeconds = number(get("Resync Tolerance s"), d.toleranceSeconds),
        followPitch = bool(get("Follow Pitch"), d.followPitch),
        onTrackChange = str(get("On Track Change"), ""):lower() == "pause" and "pause" or "stop",
        verbose = bool(get("Verbose Log"), d.verbose),
        webPort = math.max(0, math.floor(number(get("Web Port"), d.webPort))),
    }
end

return M
end
__modules["pixera"] = function()
-- The engine's adapter onto Pixera's Control Lua API.
--
-- Control Lua works with objects: Pixera.Timelines.getTimelineFromName(name)
-- returns a timeline (nil when there is none) whose methods are called with a
-- dot, e.g. tl.getFps(), tl.setCurrentTime(frames), tl.getCueFromName(name)
-- and cue.getTime(). That's how Pixera's own library modules call it
-- (FadeTimelineLayer, ApplyCueGenerator, TimelineRunner).
--
-- Every call is protected: a deleted timeline or an API that differs in some
-- Pixera version logs an error instead of stopping the module. Errors are
-- logged a limited number of times.

local M = {}

local function trim(s)
    return (tostring(s):gsub("^%s+", ""):gsub("%s+$", ""))
end

-- The key two lookups of the same timeline or cue share (the objects
-- themselves may differ).
function M.key(name)
    return trim(name):lower()
end

function M.new(Pixera, log)
    local errors = 0

    local function call(what, f, ...)
        if type(f) ~= "function" then
            errors = errors + 1
            if errors <= 20 then
                log("CLX: Pixera." .. what .. " is not available")
            end
            return nil
        end
        local ok, result = pcall(f, ...)
        if not ok then
            errors = errors + 1
            if errors <= 20 then
                log("CLX: Pixera." .. what .. " failed: " .. tostring(result))
            end
            return nil
        end
        return result
    end

    local T = Pixera.Timelines
    local px = { log = log }

    -- Returns the timeline and its key, or nil.
    function px.findTimeline(name)
        local tl = call("Timelines.getTimelineFromName", T.getTimelineFromName, name)
        if tl ~= nil then
            return tl, M.key(name)
        end
        -- Titles often differ from timeline names only by case or trailing
        -- spaces ("MY TRACK (EXTENDED MIX) ").
        local want = M.key(name)
        for _, t in pairs(call("Timelines.getTimelines", T.getTimelines) or {}) do
            local n = call("Timeline.getName", t.getName)
            if n and M.key(n) == want then
                return t, want
            end
        end
        return nil
    end

    function px.findCue(tl, name)
        local cue = call("Timeline.getCueFromName", tl.getCueFromName, name)
        if cue == nil then
            local want = M.key(name)
            for _, c in pairs(call("Timeline.getCues", tl.getCues) or {}) do
                local n = call("Cue.getName", c.getName)
                if n and M.key(n) == want then
                    cue = c
                    break
                end
            end
        end
        if cue == nil then return nil end
        return tonumber(call("Cue.getTime", cue.getTime))
    end

    function px.fps(tl) return tonumber(call("Timeline.getFps", tl.getFps)) end
    function px.time(tl) return tonumber(call("Timeline.getCurrentTime", tl.getCurrentTime)) end
    function px.setTime(tl, frames) call("Timeline.setCurrentTime", tl.setCurrentTime, math.floor(frames)) end
    function px.transport(tl, mode) call("Timeline.setTransportMode", tl.setTransportMode, mode) end
    function px.speed(tl, factor) call("Timeline.setSpeedFactor", tl.setSpeedFactor, factor) end

    -- Feeds Pixera's timecode input (Settings > SMPTE Timecode > Device Type
    -- "API"), exactly as Pixera's ArtnetTimecodeIn module does. Returns what
    -- Pixera returns: the fresh-start time, or -1 when it didn't take it.
    function px.timecode(h, m, s, f, elapsed, running, freshMode, token, format)
        return tonumber(call("Compound.setTimecodeInput", Pixera.Compound and Pixera.Compound.setTimecodeInput,
            h, m, s, f, elapsed, running, freshMode, token, format))
    end

    return px
end

return M
end
__modules["web"] = function()
-- The waveform web view: the module answers HTTP itself, from Pixera's own
-- HTTP server helper (see actions/init.lua), so an IFrame element in a Pixera
-- UI, or any browser, can show it.
--
--   /                  the page (page.html, with the module's settings filled in)
--   /state             every deck's track, position and playing state, as JSON
--   /waveform/<hash>   a track's .rwf as base64 text; empty until it arrives
--
-- The page polls /state about ten times a second and moves the playhead
-- smoothly in between, so Pixera only answers small requests.

local M = {}

local function escape(s)
    return (s:gsub('[%c"\\]', function(c)
        if c == '"' then return '\\"' end
        if c == "\\" then return "\\\\" end
        return string.format("\\u%04x", c:byte())
    end))
end

-- JSON for the values /state sends: tables with string keys or a list,
-- strings, finite numbers, booleans.
function M.json(v)
    local t = type(v)
    if t == "string" then
        return '"' .. escape(v) .. '"'
    elseif t == "number" then
        if v ~= v or v == math.huge or v == -math.huge then return "0" end
        if math.type(v) == "integer" then return tostring(v) end
        return (string.format("%.4f", v):gsub("%.?0+$", ""))
    elseif t == "boolean" then
        return tostring(v)
    elseif t == "table" then
        local out = {}
        if v[1] ~= nil or next(v) == nil then
            for i, x in ipairs(v) do out[i] = M.json(x) end
            return "[" .. table.concat(out, ",") .. "]"
        end
        local keys = {}
        for k in pairs(v) do keys[#keys + 1] = k end
        table.sort(keys)
        for i, k in ipairs(keys) do out[i] = '"' .. escape(k) .. '":' .. M.json(v[k]) end
        return "{" .. table.concat(out, ",") .. "}"
    end
    return "null"
end

function M.state(engine, version)
    local w = engine.waves
    local decks = {}
    for n = 1, 6 do
        local d = w.decks[n]
        if d then
            decks[#decks + 1] = {
                deck = n,
                title = d.title,
                artist = d.artist,
                hash = d.hash,
                position = d.position,
                length = d.length,
                pitch = d.pitch,
                playing = d.playing,
                waveform = d.hash ~= "" and w.waveforms[d.hash] ~= nil,
            }
        end
    end
    return { version = version, live = engine:liveDeck() or 0, decks = decks }
end

-- The page with the module's settings in it.
function M.page(template, config)
    return (template:gsub("/%*@CONFIG@%*/", function() return M.json(config) end))
end

-- Answers one request. Returns status, content type, body.
function M.handle(method, uri, engine, page, version)
    local path = tostring(uri or "/"):gsub("^%a+://[^/]*", ""):match("^[^?#]*")
    if path == "" then path = "/" end
    if method ~= nil and method ~= "GET" and method ~= "HEAD" then
        return 405, "text/plain", "GET only"
    end
    if path == "/" or path == "/index.html" then
        return 200, "text/html; charset=utf-8", page
    elseif path == "/state" then
        return 200, "application/json", M.json(M.state(engine, version))
    end
    local hash = path:match("^/waveform/(%x+)$")
    if hash then
        -- Empty until the waveform arrives: the page asks again.
        return 200, "text/plain", engine.waves:base64(hash:lower()) or ""
    end
    return 404, "text/plain", "not found"
end

return M
end
__modules["page"] = function() return [=[
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>CLX waveforms</title>
<style>
  html, body { margin: 0; height: 100%; overflow: hidden; background: var(--bg); color: #e8e8e8;
    font: 13px/1.3 system-ui, -apple-system, "Segoe UI", sans-serif; user-select: none; }
  #lanes { position: absolute; inset: 0; display: flex; flex-direction: column; gap: 4px; padding: 4px;
    box-sizing: border-box; }
  .lane { flex: 1 1 0; min-height: 0; display: flex; flex-direction: column; background: rgba(255,255,255,0.04);
    border-radius: 4px; overflow: hidden; }
  .head { flex: none; display: flex; align-items: baseline; gap: 8px; padding: 3px 8px; white-space: nowrap; }
  .num { font-weight: 700; color: #fff; min-width: 1em; }
  .live { display: none; font-size: 10px; font-weight: 700; padding: 0 5px; border-radius: 3px;
    background: #e0313b; color: #fff; }
  .lane.is-live .live { display: inline-block; }
  .title { flex: 1 1 auto; overflow: hidden; text-overflow: ellipsis; color: #ddd; }
  .time { font-variant-numeric: tabular-nums; color: #aaa; }
  .wave { flex: 1 1 0; min-height: 0; position: relative; cursor: grab; touch-action: none; }
  .wave.dragging { cursor: grabbing; }
  .mini { flex: none; height: 18%; max-height: 28px; min-height: 10px; position: relative; display: none; }
  body.zoomed .mini { display: block; }
  canvas { position: absolute; inset: 0; width: 100%; height: 100%; display: block; }
  .note { position: absolute; inset: 0; display: flex; align-items: center; justify-content: center;
    color: #888; pointer-events: none; }
  #bar { position: absolute; bottom: 8px; right: 10px; display: flex; gap: 4px; z-index: 2; opacity: 0.55; }
  #bar:hover { opacity: 1; }
  #bar button { font: inherit; color: #eee; background: rgba(40,40,40,0.9); border: 1px solid #555;
    border-radius: 4px; padding: 1px 8px; cursor: pointer; }
  #zoomLabel { min-width: 3.5em; }
  #banner { position: absolute; left: 50%; top: 50%; transform: translate(-50%, -50%); color: #999; display: none; }
  body.hide-head .head, body.hide-bar #bar { display: none; }
</style>
</head>
<body>
<div id="lanes"></div>
<div id="bar">
  <button id="out" title="Zoom out (-)">&minus;</button>
  <button id="zoomLabel" title="Whole track (0)">Fit</button>
  <button id="in" title="Zoom in (+)">+</button>
</div>
<div id="banner"></div>
<script>
"use strict";
// CLX for Pixera's waveform view. Served by the module itself; see web.lua.
var CONFIG = /*@CONFIG@*/;

// ── Waveform data (no DOM: tests/page.js runs this part in node) ─────────
var CLXWave = (function () {
  // Parses an .rwf (base64): int32 version, channels, sampleRate,
  // samplesPerPixel, bits, length; int8 min/max per channel per pixel;
  // optional "CLRS", int32 count, rgb bytes. Returns null when it isn't one.
  function parseRwf(bytes) {
    if (bytes.length < 24) return null;
    var view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    var channels = view.getInt32(4, true), sampleRate = view.getInt32(8, true);
    var samplesPerPixel = view.getInt32(12, true), bits = view.getInt32(16, true), length = view.getInt32(20, true);
    if (length <= 0 || channels <= 0 || channels > 64 || bits !== 8 || sampleRate <= 0 || samplesPerPixel <= 0) return null;
    if (24 + length * channels * 2 > bytes.length) return null;
    var peaks = new Int8Array(bytes.buffer, bytes.byteOffset + 24, length * channels * 2);
    var min = new Int8Array(length), max = new Int8Array(length);
    for (var p = 0; p < length; p++) {
      var lo = 127, hi = -128;
      for (var c = 0; c < channels; c++) {
        var i = (p * channels + c) * 2;
        if (peaks[i] < lo) lo = peaks[i];
        if (peaks[i + 1] > hi) hi = peaks[i + 1];
      }
      min[p] = lo; max[p] = hi;
    }
    var colors = null, marker = 24 + length * channels * 2;
    if (bytes.length >= marker + 8 && bytes[marker] === 67 && bytes[marker + 1] === 76 &&
        bytes[marker + 2] === 82 && bytes[marker + 3] === 83) {
      var count = Math.min(view.getInt32(marker + 4, true), length);
      if (count > 0 && marker + 8 + count * 3 <= bytes.length) {
        colors = new Uint8Array(length * 3);
        colors.set(bytes.subarray(marker + 8, marker + 8 + count * 3));
      }
    }
    return { length: length, rate: sampleRate / samplesPerPixel, duration: length * samplesPerPixel / sampleRate,
      levels: pyramid(min, max, colors) };
  }

  function fromBase64(text) {
    var s = atob(text), bytes = new Uint8Array(s.length);
    for (var i = 0; i < s.length; i++) bytes[i] = s.charCodeAt(i);
    return parseRwf(bytes);
  }

  // Level k merges 2^k waveform pixels, so drawing any zoom reads about one
  // entry per screen column.
  function pyramid(min, max, colors) {
    var levels = [{ min: min, max: max, rgb: colors }];
    while (levels[levels.length - 1].min.length > 1) {
      var a = levels[levels.length - 1], n = Math.ceil(a.min.length / 2);
      var b = { min: new Int8Array(n), max: new Int8Array(n), rgb: a.rgb ? new Uint8Array(n * 3) : null };
      for (var i = 0; i < n; i++) {
        var j = i * 2, k = Math.min(j + 1, a.min.length - 1);
        b.min[i] = Math.min(a.min[j], a.min[k]);
        b.max[i] = Math.max(a.max[j], a.max[k]);
        if (b.rgb) for (var c = 0; c < 3; c++) b.rgb[i * 3 + c] = (a.rgb[j * 3 + c] + a.rgb[k * 3 + c]) >> 1;
      }
      levels.push(b);
    }
    return levels;
  }

  // The columns for `width` screen columns showing waveform pixels
  // [start, start + span): per column the min, max (-128..127) and colour,
  // or null where the view is past either end of the track. Each column
  // reads every level entry it touches, from a level whose entries are at
  // most half a column wide, so no peak is ever skipped.
  function columns(wave, start, span, width) {
    var perColumn = span / width;
    var level = Math.max(0, Math.min(wave.levels.length - 1, Math.floor(Math.log2(Math.max(perColumn / 2, 1)))));
    var L = wave.levels[level], scale = 1 << level, n = L.min.length, out = new Array(width);
    for (var x = 0; x < width; x++) {
      var a = Math.floor((start + x * perColumn) / scale), b = Math.ceil((start + (x + 1) * perColumn) / scale);
      if (b <= a) b = a + 1;
      if (b <= 0 || a >= n) { out[x] = null; continue; }
      a = Math.max(a, 0); b = Math.min(b, n);
      var lo = 127, hi = -128, r = 0, g = 0, bl = 0;
      for (var i = a; i < b; i++) {
        if (L.min[i] < lo) lo = L.min[i];
        if (L.max[i] > hi) hi = L.max[i];
        if (L.rgb) { r += L.rgb[i * 3]; g += L.rgb[i * 3 + 1]; bl += L.rgb[i * 3 + 2]; }
      }
      var count = b - a;
      out[x] = { min: lo, max: hi, rgb: L.rgb ? [r / count | 0, g / count | 0, bl / count | 0] : null };
    }
    return out;
  }

  // Which waveform pixels a lane shows: the whole track at zoom 1; zoomed,
  // a window that keeps the playhead at `anchor` (0..1 across the view), or
  // the window the user dragged to.
  function window_(length, zoom, playheadPx, anchor, panCenter) {
    if (zoom <= 1) return { start: 0, span: length };
    var span = length / zoom;
    var center = panCenter != null ? panCenter : playheadPx + (0.5 - anchor) * span;
    return { start: center - span / 2, span: span };
  }

  // The playhead between polls: last reported position, run on at the
  // reported pitch while playing, for at most a second.
  function extrapolate(deck, receivedAt, now) {
    if (!deck.playing) return deck.position;
    var dt = Math.min(Math.max(now - receivedAt, 0), 1000) / 1000;
    return deck.position + dt * (deck.pitch || 1);
  }

  function clock(seconds) {
    if (!(seconds >= 0)) seconds = 0;
    var m = Math.floor(seconds / 60), s = seconds - m * 60;
    return m + ":" + (s < 10 ? "0" : "") + s.toFixed(1);
  }

  return { parseRwf: parseRwf, fromBase64: fromBase64, columns: columns, window: window_,
    extrapolate: extrapolate, clock: clock };
})();

// ── The page ─────────────────────────────────────────────────────────────
if (typeof document !== "undefined") (function () {
  var params = new URLSearchParams(location.search);
  function param(name, fallback) { var v = params.get(name); return v == null || v === "" ? fallback : v; }
  function color(v, fallback) { v = param(v, fallback); return /^[0-9a-f]{3,8}$/i.test(v) ? "#" + v : v; }

  var opts = {
    decks: param("deck", "").split(/[ ,]+/).map(Number).filter(function (n) { return n >= 1 && n <= 6; }),
    zoom: Math.max(1, Number(param("zoom", 1)) || 1),
    anchor: Math.min(0.95, Math.max(0.05, Number(param("anchor", 0.5)) || 0.5)),
    poll: Math.max(30, Number(param("poll", 100)) || 100),
    color: color("color", "4fb3ff"),
    playhead: color("playhead", "ffffff"),
    bg: color("bg", "111111"),
    played: Math.min(1, Math.max(0, Number(param("dim", 0.45)))),
    useColors: param("colors", "1") !== "0",
  };
  document.documentElement.style.setProperty("--bg", opts.bg);
  if (param("head", "1") === "0") document.body.classList.add("hide-head");
  if (param("controls", "1") === "0") document.body.classList.add("hide-bar");

  var zoom = opts.zoom, MAX_ZOOM = 256;
  var lanesEl = document.getElementById("lanes"), banner = document.getElementById("banner");
  var lanes = {};          // deck -> lane
  var waves = {};          // hash -> parsed waveform, or "loading"
  var state = null, receivedAt = 0, failures = 0;

  function setZoom(z, keepPan) {
    zoom = Math.min(MAX_ZOOM, Math.max(1, z));
    document.getElementById("zoomLabel").textContent = zoom <= 1 ? "Fit" : (zoom < 10 ? zoom.toFixed(1) : Math.round(zoom)) + "×";
    document.body.classList.toggle("zoomed", zoom > 1);
    if (!keepPan) for (var d in lanes) lanes[d].pan = null;
  }
  document.getElementById("in").onclick = function () { setZoom(zoom * 2); };
  document.getElementById("out").onclick = function () { setZoom(zoom / 2); };
  document.getElementById("zoomLabel").onclick = function () { setZoom(1); };
  addEventListener("keydown", function (e) {
    if (e.key === "+" || e.key === "=") setZoom(zoom * 2);
    else if (e.key === "-" || e.key === "_") setZoom(zoom / 2);
    else if (e.key === "0") setZoom(1);
  });
  setZoom(zoom);

  function makeLane(n) {
    var el = document.createElement("div");
    el.className = "lane";
    el.innerHTML = '<div class="head"><span class="num"></span><span class="live">LIVE</span>' +
      '<span class="title"></span><span class="time"></span></div>' +
      '<div class="wave"><canvas></canvas><div class="note"></div></div><div class="mini"><canvas></canvas></div>';
    var lane = { deck: n, el: el, pan: null, panUntil: 0,
      num: el.querySelector(".num"), title: el.querySelector(".title"), time: el.querySelector(".time"),
      waveEl: el.querySelector(".wave"), canvas: el.querySelector(".wave canvas"), note: el.querySelector(".note"),
      mini: el.querySelector(".mini canvas"), miniKey: "" };
    lane.num.textContent = n;
    attachGestures(lane);
    return lane;
  }

  // Wheel or pinch zooms around the pointer; dragging pans for a few
  // seconds, then the view follows the playhead again. Double-click: fit.
  function attachGestures(lane) {
    var w = lane.waveEl, pointers = {}, last = null, pinch = null;
    function viewAt(clientX) {
      var rect = w.getBoundingClientRect();
      return { frac: (clientX - rect.left) / Math.max(rect.width, 1), width: rect.width };
    }
    function zoomAround(factor, clientX) {
      var info = lane.lastView;
      if (!info) { setZoom(zoom * factor); return; }
      var v = viewAt(clientX), px = info.start + v.frac * info.span;
      var before = zoom;
      setZoom(zoom * factor, true);
      if (zoom === before) return;
      if (zoom <= 1) { lane.pan = null; return; }
      var span = info.length / zoom;
      lane.pan = px - v.frac * span + span / 2;
      lane.panUntil = performance.now() + 4000;
    }
    w.addEventListener("wheel", function (e) {
      e.preventDefault();
      zoomAround(Math.pow(2, -e.deltaY / (e.deltaMode === 1 ? 6 : 200)), e.clientX);
    }, { passive: false });
    w.addEventListener("dblclick", function () { setZoom(1); });
    w.addEventListener("pointerdown", function (e) {
      w.setPointerCapture(e.pointerId);
      pointers[e.pointerId] = e.clientX;
      last = e.clientX;
      w.classList.add("dragging");
    });
    w.addEventListener("pointermove", function (e) {
      if (!(e.pointerId in pointers)) return;
      pointers[e.pointerId] = e.clientX;
      var ids = Object.keys(pointers);
      if (ids.length >= 2) {
        var d = Math.abs(pointers[ids[0]] - pointers[ids[1]]);
        if (pinch) zoomAround(d / Math.max(pinch, 1), (pointers[ids[0]] + pointers[ids[1]]) / 2);
        pinch = d;
        return;
      }
      var info = lane.lastView;
      if (info && zoom > 1 && last != null) {
        var dx = e.clientX - last;
        lane.pan = (lane.pan != null ? lane.pan : info.start + info.span / 2) - dx / Math.max(viewAt(0).width, 1) * info.span;
        lane.panUntil = performance.now() + 4000;
      }
      last = e.clientX;
    });
    function up(e) {
      delete pointers[e.pointerId];
      if (Object.keys(pointers).length < 2) pinch = null;
      if (Object.keys(pointers).length === 0) { last = null; w.classList.remove("dragging"); }
    }
    w.addEventListener("pointerup", up);
    w.addEventListener("pointercancel", up);
  }

  // The decks in the address (?deck=1,2), or else every deck with a track
  // among the module's Decks.
  function shownDecks() {
    if (opts.decks.length) return opts.decks;
    var out = [], allowed = CONFIG.decks || [];
    if (state) state.decks.forEach(function (d) {
      if (d.title !== "" && (!allowed.length || allowed.indexOf(d.deck) >= 0)) out.push(d.deck);
    });
    return out;
  }

  function layout() {
    var want = shownDecks(), key = want.join(",");
    if (key === layout.key) return;
    layout.key = key;
    lanesEl.textContent = "";
    want.forEach(function (n) {
      if (!lanes[n]) lanes[n] = makeLane(n);
      lanesEl.appendChild(lanes[n].el);
    });
  }

  // waves[hash]: a parsed waveform, "loading", or { retryAt } after an
  // empty or broken answer.
  function loadWave(hash) {
    var w = waves[hash];
    if (!hash || w === "loading" || (w && w.levels) || (w && performance.now() < w.retryAt)) return;
    waves[hash] = "loading";
    var retry = { retryAt: performance.now() + 2000 };
    fetch("waveform/" + hash, { cache: "no-store" }).then(function (r) { return r.text(); }).then(function (text) {
      waves[hash] = (text && CLXWave.fromBase64(text.trim())) || retry;
    }).catch(function () { waves[hash] = retry; });
  }

  function poll() {
    fetch("state", { cache: "no-store" }).then(function (r) { return r.json(); }).then(function (s) {
      state = s;
      receivedAt = performance.now();
      failures = 0;
      banner.style.display = "none";
      layout();
      s.decks.forEach(function (d) { if (d.waveform) loadWave(d.hash); });
      if (!shownDecks().length) { banner.textContent = "Waiting for CLX…"; banner.style.display = "block"; }
    }).catch(function () {
      if (++failures >= 5) { banner.textContent = "No connection to the CLX module"; banner.style.display = "block"; }
    }).then(function () { setTimeout(poll, opts.poll); });
  }

  function size(canvas) {
    var dpr = window.devicePixelRatio || 1;
    var w = Math.max(1, Math.round(canvas.clientWidth * dpr)), h = Math.max(1, Math.round(canvas.clientHeight * dpr));
    if (canvas.width !== w || canvas.height !== h) { canvas.width = w; canvas.height = h; }
    return { w: w, h: h, dpr: dpr };
  }

  function parseColor(c) {
    var ctx = parseColor.ctx || (parseColor.ctx = document.createElement("canvas").getContext("2d"));
    ctx.fillStyle = "#000"; ctx.fillStyle = c;
    var m = /^#([0-9a-f]{2})([0-9a-f]{2})([0-9a-f]{2})/i.exec(ctx.fillStyle);
    return m ? [parseInt(m[1], 16), parseInt(m[2], 16), parseInt(m[3], 16)] : [79, 179, 255];
  }
  var baseRgb = parseColor(opts.color);

  // The waveform into ImageData, one column per device pixel, mirrored
  // min/max around the centre line.
  function drawWave(canvas, wave, start, span, dimBefore) {
    var s = size(canvas), ctx = canvas.getContext("2d");
    var img = canvas.img;
    if (!img || img.width !== s.w || img.height !== s.h) {
      img = canvas.img = ctx.createImageData(s.w, s.h);
      canvas.px = new Uint32Array(img.data.buffer);
    }
    var px = canvas.px;
    px.fill(0);
    var cols = CLXWave.columns(wave, start, span, s.w), half = (s.h - 1) / 2;
    for (var x = 0; x < s.w; x++) {
      var c = cols[x];
      if (!c) continue;
      var rgb = opts.useColors && c.rgb ? c.rgb : baseRgb;
      var k = (start + (x + 0.5) * span / s.w) < dimBefore ? 1 - opts.played : 1;
      var value = (255 << 24) | ((rgb[2] * k) << 16) | ((rgb[1] * k) << 8) | (rgb[0] * k);
      var top = Math.round(half - c.max / 128 * half), bottom = Math.round(half - c.min / 128 * half);
      if (bottom < top) { var t = top; top = bottom; bottom = t; }
      top = Math.max(0, top); bottom = Math.min(s.h - 1, bottom);
      for (var y = top; y <= bottom; y++) px[y * s.w + x] = value;
    }
    ctx.putImageData(img, 0, 0);
    return { ctx: ctx, s: s };
  }

  function line(ctx, s, x, colorStr, width) {
    ctx.fillStyle = colorStr;
    ctx.fillRect(Math.round(x - width * s.dpr / 2), 0, Math.max(1, Math.round(width * s.dpr)), s.h);
  }

  function frame() {
    var now = performance.now();
    if (state) {
      var byDeck = {};
      state.decks.forEach(function (d) { byDeck[d.deck] = d; });
      shownDecks().forEach(function (n) {
        var lane = lanes[n], d = byDeck[n];
        if (!lane) return;
        lane.el.classList.toggle("is-live", state.live === n);
        if (!d) { lane.note.textContent = "No track"; lane.title.textContent = ""; lane.time.textContent = ""; return; }
        lane.title.textContent = d.title + (d.artist ? " — " + d.artist : "");
        var pos = CLXWave.extrapolate(d, receivedAt, now);
        var wave = waves[d.hash];
        if (wave && !wave.levels) wave = null;
        var length = wave ? wave.duration : d.length;
        lane.time.textContent = CLXWave.clock(pos) + (length > 0 ? "  −" + CLXWave.clock(length - pos) : "");
        if (!wave) {
          lane.note.textContent = d.hash ? "Waiting for the waveform…" : "No track";
          var cs = size(lane.canvas), cx = lane.canvas.getContext("2d");
          cx.clearRect(0, 0, cs.w, cs.h);
          if (length > 0) line(cx, cs, pos / length * cs.w, opts.playhead, 2);
          lane.lastView = null;
          lane.drawn = "";
          return;
        }
        lane.note.textContent = "";
        if (lane.pan != null && now > lane.panUntil) lane.pan = null;
        var head = pos * wave.rate;
        var view = CLXWave.window(wave.length, zoom, head, opts.anchor, lane.pan);
        lane.lastView = { start: view.start, span: view.span, length: wave.length };
        // Redraw only when something on screen moved by a device pixel.
        var cw = lane.canvas.clientWidth * (window.devicePixelRatio || 1);
        var key = [d.hash, Math.round(view.start / view.span * cw), Math.round(view.span), cw,
          lane.canvas.clientHeight, Math.round((head - view.start) / view.span * cw), zoom > 1].join("/");
        if (key === lane.drawn) return;
        lane.drawn = key;
        var r = drawWave(lane.canvas, wave, view.start, view.span, head);
        line(r.ctx, r.s, (head - view.start) / view.span * r.s.w, opts.playhead, 2);
        if (zoom > 1) drawMini(lane, wave, view, head);
      });
    }
    requestAnimationFrame(frame);
  }

  // Zoomed: the whole track underneath, with the visible window marked.
  function drawMini(lane, wave, view, head) {
    var s = size(lane.mini), key = wave.length + "/" + s.w + "x" + s.h + "/" + lane.deck;
    var ctx = lane.mini.getContext("2d");
    if (lane.miniKey !== key || !lane.miniImage) {
      drawWave(lane.mini, wave, 0, wave.length, -1);
      lane.miniImage = ctx.getImageData(0, 0, s.w, s.h);
      lane.miniKey = key;
    } else {
      ctx.putImageData(lane.miniImage, 0, 0);
    }
    ctx.fillStyle = "rgba(0,0,0,0.45)";
    ctx.fillRect(0, 0, s.w * head / wave.length, s.h);
    ctx.strokeStyle = "rgba(255,255,255,0.8)";
    ctx.lineWidth = Math.max(1, s.dpr);
    ctx.strokeRect(view.start / wave.length * s.w, 0.5, view.span / wave.length * s.w, s.h - 1);
    line(ctx, s, head / wave.length * s.w, opts.playhead, 1.5);
  }

  poll();
  requestAnimationFrame(frame);
})();
</script>
</body>
</html>
]=] end
return { version = "0.3.0", msgpack = require("msgpack"), clx = require("clx"),
    engine = require("engine"), pixera = require("pixera"), waveform = require("waveform"),
    md5 = require("md5"), web = require("web"), page = require("page") }

end)()

local get = function(name) return self.helper:getProperty(name) end
local settings = self.clx.engine.settingsFromProperties(get)
local px = self.clx.pixera.new(api, function(message) pixc.log(message) end)
self.engine = self.clx.engine.new(px, settings)
self.sources = {}

-- One CLX datagram. A plain function rather than an action, as it runs for
-- every packet (hundreds a second); `receive` calls it too.
local receiveErrors = 0
self.handlePacket = function(data, ip)
    local engine, network = self.engine, self.network
    if engine == nil or data == nil then
        return
    end
    if ip ~= nil and network ~= nil and not self.sources[ip] then
        -- A sender we haven't heard before: ask it for every deck's title now.
        self.sources[ip] = true
        network:sendTo(self.clx.clx.JOIN_PACKET, ip, 7000)
    end
    local ok, err = pcall(engine.packet, engine, data, ip)
    if not ok then
        receiveErrors = receiveErrors + 1
        if receiveErrors <= 20 then
            pixc.log("CLX: packet error: " .. tostring(err))
        end
    end
end

-- The CLX socket: receives on the CLX port, sends joins to senders' port 7000.
local port = tonumber(get("Port")) or 3650
local adapter = root.Utils.Network.convertLocalAdapterEntry(get("Adapter IP") or "Any")
local multicast = self.helper.toBool(get("Multicast"), true)
self.network = createPixcNetwork()
self.network:configureUdp(
    "255.255.255.255", 7000, adapter, port,
    function(handle, data, ip)
        self.handlePacket(data, ip)
    end,
    function(handle, err)
        pixc.log("CLX: socket closed: " .. tostring(err))
    end)
self.network:enableBroadcast()
self.network:enableReuseAddress()
if multicast then
    self.network:joinMulticast(self.clx.clx.MULTICAST_GROUP)
end
self.network:setStatusCallbacks(
    function(...) if settings.verbose then pixc.log(...) end end,
    function(isOpen) self.connected = isOpen end)
self.network:start()
-- Ask every sender on the network to resend its decks' titles now.
self.network:send(self.clx.clx.JOIN_PACKET)

-- The waveform web view, answered by Pixera's own HTTP helper as in its
-- HttpServer module.
local webPort = settings.webPort
self.webUrl = nil
if webPort > 0 then
    local ok, err = pcall(function()
        require "pixcProtocolHttp"
        local page = self.clx.web.page(self.clx.page, { version = self.clx.version, decks = (function()
            local list = {}
            for n = 1, 6 do if settings.decks[n] then list[#list + 1] = n end end
            return list
        end)() })
        local web = createPixcNetwork()
        local http = createPixcProtocolHttp()
        self.web, self.http = web, http
        http:setStatusCallbacks(function(...) if settings.verbose then pixc.log(...) end end)
        http:configureServer()
        http:create()
        local webErrors = 0
        http:setHttpCallback(function(hdl, request)
            local ok2, err2 = pcall(function()
                local status, kind, body = self.clx.web.handle(request["method"], request["uri"], self.engine, page,
                    self.clx.version)
                local response = http:buildHttpResponse(status, kind, body, true)
                web:sendOverConnection(web:getSocket(hdl.getHandleInt()), response)
            end)
            if not ok2 then
                webErrors = webErrors + 1
                if webErrors <= 20 then pixc.log("CLX: web request failed: " .. tostring(err2)) end
            end
        end)
        web:setDestinationFunction(http:getInstance(), "addInputData")
        web:configureTcpServer(adapter, webPort,
            function(handle, data) end,
            function(handle) end,
            function(handle, closeErr) http:clearQueue(handle) end)
        web:setStatusCallbacks(
            function(...) if settings.verbose then pixc.log(...) end end,
            function(isOpen) self.webOpen = isOpen end,
            function(count) end)
        web:start()
    end)
    if ok then
        self.webUrl = "http://" .. ((adapter ~= nil and adapter ~= "" and adapter ~= "0.0.0.0") and adapter or "<this machine>")
            .. ":" .. webPort .. "/"
    else
        pixc.log("CLX: waveform web view not started: " .. tostring(err))
    end
end

-- Every 100 ms: the watchdog, and asking senders for waveforms still missing.
self.watchdogTimer = root.Utils.Timer.setInterval(function()
    local engine = self.engine
    if engine == nil then return end
    engine:watchdog()
    for _, r in ipairs(engine.waves:tick(100)) do
        self.network:sendTo(r.packet, r.ip, self.clx.waveform.REQUEST_PORT)
        if port ~= self.clx.waveform.REQUEST_PORT then
            self.network:sendTo(r.packet, r.ip, port)
        end
    end
end, 100)
self.tickTimer = root.Utils.Timer.setInterval(function()
    if self.engine ~= nil then self.engine:tick() end
end, 1000)

pixc.log("CLX " .. self.clx.version .. ": listening on port " .. port .. (multicast and (" and " .. self.clx.clx.MULTICAST_GROUP) or "")
    .. ", mode " .. settings.mode .. (self.webUrl and (", waveforms at " .. self.webUrl) or ""))
self.isInit = true
self.lockInit = false
pixc.report(true)
