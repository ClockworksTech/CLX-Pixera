-- init: start receiving CLX with the module's current properties.
-- Opens the CLX port itself (no Udp module needed), joins the CLX multicast
-- group, and starts the watchdog and timecode timers.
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
-- CLX for Pixera 0.2.0 (built from src/ by build.lua; don't edit)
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
__modules["clx"] = function()
-- CLX packet decoding: the first byte says what the packet is, the rest is a
-- MessagePack map. Only what driving timelines needs is decoded; everything
-- else (waveforms, beat grids, cues, events) is recognised and skipped.

local msgpack = require("msgpack")

local M = {}

M.CONTROL = 0x00
M.DECK = 0x01
M.META = 0x02
M.EVENT = 0x04
M.DATA = 0x05
M.JOIN = 0x09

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
-- ("deck", "meta", "leader", "control") or nil, reason for anything not used.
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
        -- is the msgpack ClxLeaderDataPacket; anything else (waveforms, beat
        -- grids, cues) is fragmented binary this module doesn't use.
        local p, err = msgpack.decode(payload, 2)
        if type(p) ~= "table" then return nil, err or "data: not a map" end
        if p.Type ~= "leader" or type(p.Data) ~= "string" then
            return nil, "data: " .. tostring(p.Type)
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

local clx = require("clx")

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

-- Feed one UDP payload. Returns the decoded packet, or nil.
function Engine:packet(payload)
    local p = clx.decode(payload)
    if not p then
        self.ignored = self.ignored + 1
        return nil
    end
    self.packets = self.packets + 1
    if p.kind == "deck" then
        self:onDeck(p)
    elseif p.kind == "meta" then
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
return { version = "0.2.0", msgpack = require("msgpack"), clx = require("clx"),
    engine = require("engine"), pixera = require("pixera") }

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
    local ok, err = pcall(engine.packet, engine, data)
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

self.watchdogTimer = root.Utils.Timer.setInterval(function()
    if self.engine ~= nil then self.engine:watchdog() end
end, 100)
self.tickTimer = root.Utils.Timer.setInterval(function()
    if self.engine ~= nil then self.engine:tick() end
end, 1000)

pixc.log("CLX " .. self.clx.version .. ": listening on port " .. port .. (multicast and (" and " .. self.clx.clx.MULTICAST_GROUP) or "")
    .. ", mode " .. settings.mode)
self.isInit = true
self.lockInit = false
pixc.report(true)
