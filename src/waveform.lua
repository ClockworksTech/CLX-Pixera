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
