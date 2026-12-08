-- A MessagePack encoder for the tests, writing what the Viewer's rmp_serde
-- (to_vec_named) and the Gateway write: maps with string keys, f64 as 0xcb,
-- small unsigned ints as fixint/uint8, strings as str, byte arrays as bin.
-- Lua 5.3+ only (string.pack); the decoder under test doesn't use it.

local M = {}

local Bin = {}
function M.bin(s) return setmetatable({ s = s }, Bin) end
local F32 = {}
function M.f32(x) return setmetatable({ x = x }, F32) end
local Arr = {}
function M.array(t) return setmetatable({ t = t }, Arr) end

local encode

local function str(s)
    local n = #s
    if n < 32 then return string.char(0xa0 + n) .. s end
    if n < 256 then return "\xd9" .. string.char(n) .. s end
    if n < 65536 then return string.pack(">Bs2", 0xda, s) end
    return string.pack(">Bs4", 0xdb, s)
end

local function int(v)
    if v >= 0 then
        if v < 128 then return string.char(v) end
        if v < 256 then return string.pack(">BB", 0xcc, v) end
        if v < 65536 then return string.pack(">BI2", 0xcd, v) end
        if v < 2 ^ 32 then return string.pack(">BI4", 0xce, v) end
        return string.pack(">BI8", 0xcf, v)
    end
    if v >= -32 then return string.char(0x100 + v) end
    if v >= -128 then return string.pack(">Bi1", 0xd0, v) end
    if v >= -32768 then return string.pack(">Bi2", 0xd1, v) end
    return string.pack(">Bi4", 0xd2, v)
end

-- `pairs` is a list of {key, value} so the field order is the struct's.
function M.map(pairs)
    local out = { #pairs < 16 and string.char(0x80 + #pairs) or string.pack(">BI2", 0xde, #pairs) }
    for _, kv in ipairs(pairs) do
        out[#out + 1] = encode(kv[1])
        out[#out + 1] = encode(kv[2])
    end
    return setmetatable({ raw = table.concat(out) }, { __index = { isRaw = true } })
end

encode = function(v)
    local t = type(v)
    if v == nil then return "\xc0" end
    if t == "boolean" then return v and "\xc3" or "\xc2" end
    if t == "string" then return str(v) end
    if t == "number" then
        if math.type(v) == "integer" then return int(v) end
        return string.pack(">Bd", 0xcb, v)
    end
    local mt = getmetatable(v)
    if mt == Bin then
        local n = #v.s
        if n < 256 then return string.pack(">BB", 0xc4, n) .. v.s end
        if n < 65536 then return string.pack(">BI2", 0xc5, n) .. v.s end
        return string.pack(">BI4", 0xc6, n) .. v.s
    end
    if mt == F32 then return string.pack(">Bf", 0xca, v.x) end
    if mt == Arr then
        local n = #v.t
        local out = { n < 16 and string.char(0x90 + n) or string.pack(">BI2", 0xdc, n) }
        for i = 1, n do out[#out + 1] = encode(v.t[i]) end
        return table.concat(out)
    end
    if v.isRaw then return v.raw end
    error("can't encode " .. tostring(v))
end
M.encode = encode

-- ── CLX packets, field for field as the senders write them ────────────────

function M.deck(deck, position, opts)
    opts = opts or {}
    local fields = {
        { "Position", position + 0.0 },
        { "Position2", (opts.position2 or 0) + 0.0 },
        { "Pitch", (opts.pitch or 1) + 0.0 },
        { "NormalizedPosition", 0.25 },
        { "BPM", 128.0 },
        { "Length", 240.0 },
        { "EQLow", M.f32(0.5) },
        { "EQMid", M.f32(0.5) },
        { "EQHigh", M.f32(0.5) },
        { "Deck", deck },
        { "Beat", 1 },
    }
    if opts.ord then fields[#fields + 1] = { "Ord", opts.ord } end
    return "\x01" .. encode(M.map(fields))
end

function M.meta(deck, title)
    return "\x02" .. encode(M.map({
        { "Deck", deck }, { "Title", title }, { "Artist", "Someone" }, { "Album", "" }, { "FilePath", "" },
    }))
end

-- The Viewer's leader packet: a ClxDataPacket whose Hash is an array of 32
-- zero ints and whose Data is the msgpack ClxLeaderDataPacket.
function M.leader(liveDeck, position, project)
    local inner = encode(M.map({ { "LiveDeck", liveDeck }, { "Position", position + 0.0 }, { "Project", project or "" } }))
    local hash = {}
    for i = 1, 32 do hash[i] = 0 end
    return "\x05" .. encode(M.map({
        { "Type", "leader" }, { "Hash", M.array(hash) }, { "Total", #inner }, { "Order", 0 },
        { "TotalPackets", 1 }, { "Data", M.bin(inner) },
    }))
end

-- A synthetic .rwf: `length` pixels of `channels` channels, peaks from
-- `peak(p, c)` -> min, max, and an optional colour table.
function M.rwf(length, channels, peak, withColors, sampleRate, samplesPerPixel)
    local parts = { string.pack("<i4i4i4i4i4i4", 2, channels, sampleRate or 44100, samplesPerPixel or 441, 8, length) }
    for p = 0, length - 1 do
        for c = 0, channels - 1 do
            local lo, hi = peak(p, c)
            parts[#parts + 1] = string.pack("<i1i1", lo, hi)
        end
    end
    if withColors then
        parts[#parts + 1] = "CLRS" .. string.pack("<i4", length)
        for p = 0, length - 1 do parts[#parts + 1] = string.char(p % 256, 255 - p % 256, 128) end
    end
    return table.concat(parts)
end

-- The waveform payload a sender transmits: msgpack {Hash, Data, Replace}.
function M.waveformPayload(hash, rwf, replace)
    local fields = { { "Hash", M.bin(hash) }, { "Data", M.bin(rwf) } }
    if replace ~= nil then fields[#fields + 1] = { "Replace", replace } end
    return encode(M.map(fields))
end

-- `payload` cut into 0x05 "waveform" fragments of `size` bytes. The envelope
-- Hash is the track hash as an array of ints, as the Viewer and Gateway send
-- it ([u8; 32] without serde_bytes), or bin with `binHash`.
function M.fragments(hash, payload, size, opts)
    opts = opts or {}
    local out, count = {}, math.max(1, math.ceil(#payload / size))
    local envelopeHash = {}
    for i = 1, #hash do envelopeHash[i] = hash:byte(i) end
    for i = 0, count - 1 do
        local fields = {
            { "Type", "waveform" },
            { "Hash", opts.binHash and M.bin(hash) or M.array(envelopeHash) },
            { "Total", #payload }, { "Order", i },
        }
        if not opts.noTotalPackets then fields[#fields + 1] = { "TotalPackets", count } end
        fields[#fields + 1] = { "Data", M.bin(payload:sub(i * size + 1, (i + 1) * size)) }
        out[#out + 1] = "\x05" .. encode(M.map(fields))
    end
    return out
end

function M.control()
    return "\x00" .. encode(M.map({
        { "UpfaderA", 1.0 }, { "UpfaderB", 0.0 }, { "UpfaderC", 0.0 }, { "UpfaderD", 0.0 },
        { "UpfaderE", 0.0 }, { "UpfaderF", 0.0 }, { "Crossfader", 0.5 }, { "SeratoActive", 1 }, { "AppState", "" },
    }))
end

return M
