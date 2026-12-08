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
