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
