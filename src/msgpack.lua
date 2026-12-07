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
