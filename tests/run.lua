-- Tests for CLX for Pixera. Run from the repo root after `lua build.lua`:
--   lua tests/run.lua
-- They load dist/ (what ships), drive it with packets encoded the way the
-- Clockworks senders encode them, and check what a fake Pixera receives. The
-- fakes have the shapes of Pixera 26.2's Control Lua: timeline and cue objects
-- with dot-called methods, Compound.setTimecodeInput, pixcNetwork,
-- Utils.Timer and pixcHelper.

package.path = "tests/?.lua;" .. package.path
local enc = require("encode")
local clx = dofile("dist/clx_bundle.lua")

local failures, checks = 0, 0
local function check(cond, what)
    checks = checks + 1
    if not cond then
        failures = failures + 1
        print("FAIL " .. what .. "  (line " .. debug.traceback("", 2):match("run.lua:(%d+)") .. ")")
    end
end
local function near(a, b, eps) return type(a) == "number" and math.abs(a - b) <= (eps or 1e-9) end

-- ── A fake Pixera ─────────────────────────────────────────────────────────
local function fakePixera()
    local P = { logs = {}, timelines = {}, tcCalls = {}, tcReply = nil }

    function P.addTimeline(name, fps)
        local t = { name = name, fps = fps or 30, time = 0, mode = 3, speed = 1, cues = {}, calls = {} }
        t.obj = {
            getName = function() return t.name end,
            getFps = function() return t.fps end,
            getCurrentTime = function() return t.time end,
            setCurrentTime = function(f)
                assert(math.type(f) == "integer", "setCurrentTime takes whole frames")
                t.time = f; t.calls[#t.calls + 1] = "time " .. f
            end,
            setTransportMode = function(m) t.mode = m; t.calls[#t.calls + 1] = "mode " .. m end,
            setSpeedFactor = function(x) t.speed = x; t.calls[#t.calls + 1] = "speed " .. x end,
            getCueFromName = function(n)
                for _, c in ipairs(t.cues) do if c.name == n then return c.obj end end
                return nil
            end,
            getCues = function()
                local out = {}
                for i, c in ipairs(t.cues) do out[i] = c.obj end
                return out
            end,
        }
        P.timelines[#P.timelines + 1] = t
        return t
    end
    function P.addCue(t, name, frames)
        local c = { name = name, time = frames }
        c.obj = { getName = function() return c.name end, getTime = function() return c.time end }
        t.cues[#t.cues + 1] = c
        return c
    end
    -- Pixera's clock: timelines in Play advance on their own.
    function P.tick(seconds)
        for _, t in ipairs(P.timelines) do
            if t.mode == 1 then t.time = t.time + seconds * t.fps * t.speed end
        end
    end

    P.Timelines = {
        getTimelineFromName = function(name)
            for _, t in ipairs(P.timelines) do if t.name == name then return t.obj end end
            return nil
        end,
        getTimelines = function()
            local out = {}
            for i, t in ipairs(P.timelines) do out[i] = t.obj end
            return out
        end,
    }
    P.Compound = {
        setTimecodeInput = function(h, m, s, f, elapsed, running, freshMode, token, format)
            local c = { h = h, m = m, s = s, f = f, elapsed = elapsed, running = running, fresh = freshMode,
                token = token, format = format }
            P.tcCalls[#P.tcCalls + 1] = c
            if P.tcReply then return P.tcReply(c) end
            return freshMode == 1 and 4242.5 or 0.0
        end,
    }
    P.log = function(m) P.logs[#P.logs + 1] = m end
    return P
end

local function logged(P, needle)
    local n = 0
    for _, l in ipairs(P.logs) do if l:find(needle, 1, true) then n = n + 1 end end
    return n
end

local function engineFor(P, settings)
    return clx.engine.new(clx.pixera.new(P, P.log), settings)
end

-- Plays deck `deck` from `from` seconds for `seconds`, 60 packets a second,
-- with Pixera's clock running alongside.
local function play(e, P, deck, from, seconds, opts)
    local n = math.floor(seconds * 60 + 0.5)
    local pos = from
    for _ = 1, n do
        pos = pos + 1 / 60 * ((opts and opts.pitch) or 1)
        e:packet(enc.deck(deck, pos, opts))
        P.tick(1 / 60)
    end
    return pos
end

local function hold(e, P, deck, pos, count)
    for _ = 1, count or 10 do
        e:packet(enc.deck(deck, pos))
        P.tick(1 / 60)
    end
end

-- ── msgpack ───────────────────────────────────────────────────────────────
do
    local mp = clx.msgpack
    local function rt(v) return (mp.decode(enc.encode(v))) end
    for _, v in ipairs({ 0, 1, 127, 128, 255, 256, 65535, 65536, 2 ^ 32 - 1, 4294967296, -1, -32, -33, -128, -129, -32768, -40000 }) do
        local iv = math.tointeger(v) or v
        check(rt(iv) == v, "int " .. v)
    end
    for _, v in ipairs({ 0.0, 0.1, -2.5, 1e300, -1e-300, 5e-324, 123456.789 }) do
        check(rt(v) == v, "double " .. v)
    end
    check(near(rt(enc.f32(0.5)), 0.5) and near(rt(enc.f32(-3.25)), -3.25), "float32")
    check(near(rt(enc.f32(0.1)), 0.1, 1e-7), "float32 0.1")
    check(rt(true) == true and rt(false) == false, "bool")
    check(rt("") == "" and rt(string.rep("x", 31)) == string.rep("x", 31), "fixstr")
    check(rt(string.rep("é", 100)) == string.rep("é", 100), "str8")
    check(rt(string.rep("y", 1000)) == string.rep("y", 1000), "str16")
    check(rt(string.rep("y", 70000)) == string.rep("y", 70000), "str32")
    check(rt(enc.bin("\0\1\2\255")) == "\0\1\2\255", "bin with zero bytes")
    local a = rt(enc.array({ 1, "two", 3.5 }))
    check(a.n == 3 and a[1] == 1 and a[2] == "two" and a[3] == 3.5, "array")
    local m = rt(enc.map({ { "a", 1 }, { "b", enc.map({ { "c", "d" } }) } }))
    check(m.a == 1 and m.b.c == "d", "nested map")
    local withNil = mp.decode("\x93\x01\xc0\x03")
    check(withNil.n == 3 and withNil[2] == mp.NIL and withNil[3] == 3, "nil inside an array")
    check(mp.decode("\xcb\x00\x00") == nil, "truncated double")
    check(mp.decode("\x85\xa1a") == nil, "truncated map")
    check(mp.decode("\xc1") == nil, "reserved byte")
    check(mp.decode(nil) == nil, "not a string")
end

-- ── CLX packets ───────────────────────────────────────────────────────────
do
    local d = clx.clx.decode(enc.deck(2, 12.5, { pitch = 1.08, ord = 200 }))
    check(d.kind == "deck" and d.deck == 2 and d.position == 12.5 and near(d.pitch, 1.08) and d.ord == 200, "deck packet")
    local m = clx.clx.decode(enc.meta(3, "Tëst Track "))
    check(m.kind == "meta" and m.deck == 3 and m.title == "Tëst Track ", "meta packet")
    local l = clx.clx.decode(enc.leader(4, 3601.25, "Tour"))
    check(l.kind == "leader" and l.deck == 4 and l.position == 3601.25 and l.project == "Tour", "leader packet")
    check(clx.clx.decode(enc.control()).kind == "control", "control packet")
    check(clx.clx.decode("\x09") == nil, "join packet ignored")
    check(clx.clx.decode("\x05" .. enc.encode(enc.map({ { "Type", "waveform" }, { "Data", enc.bin("x") } }))) == nil, "waveform fragment ignored")
    check(clx.clx.decode("\x01\xff\xff") == nil, "garbage")
    check(clx.clx.decode("") == nil and clx.clx.decode(nil) == nil, "empty")
    check(clx.clx.JOIN_PACKET == "\x09", "join packet")
end

-- ── Motion ────────────────────────────────────────────────────────────────
do
    local m = clx.engine.Motion.new(8)
    m:update(1); m:update(1.5)
    check(not m.playing, "one jump is a seek, not playback")
    m:update(1.6)
    check(m.playing, "two steps forward is playback")
    for _ = 1, 7 do m:update(1.6) end
    check(m.playing, "seven stalls keep playing")
    m:update(1.6)
    check(not m.playing, "eight stalls pause")
    -- Duplicates (unicast + multicast mirror, no Ord) never pause playback.
    local dup = clx.engine.Motion.new(8)
    local pos = 0
    for _ = 1, 50 do pos = pos + 0.016; dup:update(pos); dup:update(pos) end
    check(dup.playing, "duplicated packets keep playing")
end

-- ── Mode: timeline per track ──────────────────────────────────────────────
do
    local P = fakePixera()
    local a = P.addTimeline("track a", 30)        -- name differs in case and a trailing space
    local b = P.addTimeline("Track B", 25)
    local e = engineFor(P, { mode = "timeline", checkEvery = 6, toleranceSeconds = 0.1 })

    e:packet(enc.meta(1, "Track A "))
    check(e.followers[1] and e.followers[1].key == "track a", "deck 1 bound to its timeline by title")
    hold(e, P, 1, 10.0, 3)
    check(a.mode == 2 and a.time == 300, "stopped deck parks its timeline at the deck position")

    local pos = play(e, P, 1, 10.0, 2.0)
    check(a.mode == 1, "deck playing starts the timeline")
    check(math.abs(a.time - pos * 30) <= 3, "timeline runs with the deck")
    local seeks = 0
    for _, c in ipairs(a.calls) do if c:find("^time") then seeks = seeks + 1 end end
    check(seeks <= 3, "no constant re-seeking while in sync (" .. seeks .. ")")

    a.time = a.time - 20 -- Pixera fell behind
    pos = play(e, P, 1, pos, 0.2)
    check(math.abs(a.time - pos * 30) <= 3, "drift past the tolerance is corrected")

    hold(e, P, 1, pos, 10)
    check(a.mode == 2 and a.time == math.floor(pos * 30 + 0.5), "deck stops: timeline pauses on the deck's frame")

    hold(e, P, 1, 42.0, 3)
    check(a.mode == 2 and a.time == 1260, "seek while stopped moves the timeline")

    play(e, P, 1, 42.0, 0.5, { pitch = 1.06 })
    check(near(a.speed, 1.06), "pitch sets the timeline speed")

    e:packet(enc.deck(1, 99.0, { ord = 7 }))
    e:packet(enc.deck(1, 98.0, { ord = 7 }))
    check(e.decks[1].position == 99.0, "duplicate Ord ignored")
    hold(e, P, 1, 99.0, 10)

    e:packet(enc.meta(1, "Track B"))
    check(a.mode == 3 and near(a.speed, 1), "old track's timeline stopped and speed reset")
    check(e.followers[1].key == "track b", "new track bound")
    play(e, P, 1, 0, 1.0)
    check(b.mode == 1 and math.abs(b.time - 25) <= 3, "new timeline plays at its own fps")

    -- The sender goes quiet: the watchdog stops the timeline.
    for _ = 1, 4 do e:watchdog() end -- the first only consumes the "heard" flag
    check(b.mode == 1, "a short gap doesn't stop anything")
    e:watchdog()
    check(b.mode == 2, "a silent deck stops its timeline")

    e:packet(enc.meta(2, "Unknown"))
    e:packet(enc.meta(2, "Unknown"))
    check(logged(P, "no timeline named \"Unknown\"") == 1, "missing timeline logged once")

    e:packet(enc.meta(3, "Track B"))
    check(e.followers[3] == nil and logged(P, "its timeline stays with deck 1") == 1, "second deck with the same track doesn't steal the timeline")

    local e2 = engineFor(P, { mode = "timeline", decks = { true, false } })
    e2:packet(enc.meta(2, "Track A"))
    check(e2.followers[2] == nil, "deck outside Decks ignored")
end

-- ── Live deck only ────────────────────────────────────────────────────────
do
    local P = fakePixera()
    local a = P.addTimeline("A")
    local b = P.addTimeline("B")
    local e = engineFor(P, { mode = "timeline", liveDeckOnly = true })
    e:packet(enc.meta(1, "A"))
    e:packet(enc.meta(2, "B"))
    e:packet(enc.leader(2, 0))
    play(e, P, 1, 0, 0.5)
    play(e, P, 2, 0, 0.5)
    check(a.mode == 2 and b.mode == 1, "only the leader's live deck runs its timeline")
    e:packet(enc.leader(1, 0))
    check(a.mode == 1 and b.mode == 2, "live deck change swaps them at once")
end

-- ── Mode: cue per track ───────────────────────────────────────────────────
do
    local P = fakePixera()
    local show = P.addTimeline("CLX Show", 30)
    P.addCue(show, "Track A", 1000)
    P.addCue(show, "track b", 5000)
    local e = engineFor(P, { mode = "cue" })
    e:packet(enc.meta(1, "Track A"))
    e:packet(enc.meta(2, "Track B"))

    local pos = play(e, P, 1, 10, 1.0)
    check(show.mode == 1 and math.abs(show.time - (1000 + pos * 30)) <= 3, "live deck's track runs from its cue")

    hold(e, P, 1, pos, 10)
    check(show.mode == 2, "deck stops: show pauses")
    local pos2 = play(e, P, 2, 20, 1.0)
    check(show.mode == 1 and math.abs(show.time - (5000 + pos2 * 30)) <= 3, "the deck that starts takes over at its cue (case-insensitive)")

    e:packet(enc.leader(1, 0))
    check(show.mode == 2 and math.abs(show.time - (1000 + pos * 30)) <= 1, "leader's live deck wins over the most recently started")

    e:packet(enc.meta(1, "No Cue For This"))
    play(e, P, 1, 0, 0.5)
    check(show.mode == 2 and logged(P, "no cue named \"No Cue For This\"") == 1, "track without a cue holds the show")
end

-- ── Mode: leader -> timeline ──────────────────────────────────────────────
do
    local P = fakePixera()
    local t = P.addTimeline("CLX Leader", 25)
    local e = engineFor(P, { mode = "leader", leaderOutput = "timeline", offsetFrames = 100 })
    local pos = 3600
    for _ = 1, 30 do
        pos = pos + 1 / 60
        e:packet(enc.leader(1, pos))
        P.tick(1 / 60)
    end
    check(t.mode == 1 and math.abs(t.time - (100 + pos * 25)) <= 3, "leader position drives the timeline (with offset)")
    hold(e, P, 1, 50.0, 10)
    e:packet(enc.leader(1, pos))
    check(t.mode == 2, "live deck stopped: leader timeline pauses")
    e:packet(enc.leader(0, pos))
    check(t.mode == 2, "no live deck: paused")
    e:release()
    check(t.mode == 2, "release leaves it paused")
end

-- ── Timecode labels ───────────────────────────────────────────────────────
do
    local F = clx.engine.TIMECODE_FORMATS
    local function tc(sec, fmt) return table.concat({ clx.engine.toTimecode(sec, F[fmt]) }, ":") end
    check(tc(0, "25") == "0:0:0:0", "zero")
    check(tc(3661.5, "25") == "1:1:1:12", "25 fps")
    check(tc(1.0, "24") == "0:0:1:0" and tc(59.99, "30") == "0:0:59:29", "24 and 30 fps")
    -- 29.97 drop-frame: frame 1800 (60.06 s) is labelled 00:01:00;02.
    check(tc(1800 * 1001 / 30000, "29.97 df") == "0:1:0:2", "drop frame skips ;00 and ;01 at the minute")
    check(tc(17982 * 1001 / 30000, "29.97 df") == "0:10:0:0", "but not at the tenth minute")
    check(tc(90000, "25") == "1:0:0:0", "wraps at 24 h")
end

-- ── Mode: leader -> Pixera's timecode input ───────────────────────────────
do
    local P = fakePixera()
    local e = engineFor(P, { mode = "leader", leaderOutput = "timecode",
        timecodeFormat = clx.engine.TIMECODE_FORMATS["25"], offsetFrames = 25 })
    local function last() return P.tcCalls[#P.tcCalls] end

    e:packet(enc.leader(1, 100.0))
    check(#P.tcCalls == 0, "nothing sent before anything plays")
    e:tick()
    check(#P.tcCalls == 1 and last().fresh == 0 and last().running == false, "the 1 s tick reports a stopped timecode")
    check(last().h == 0 and last().m == 1 and last().s == 41 and last().f == 0 and last().format == 2,
        "position + offset as h:m:s:f, format 2 = 25 fps")

    local pos = 100.0
    for _ = 1, 3 do pos = pos + 1 / 60; e:packet(enc.leader(1, pos)) end
    local start = last()
    check(start.fresh == 1 and start.running == true and start.token == 1, "play: fresh start with a new token")
    check(start.elapsed == 0, "the first fresh start passes 0")
    e:tick()
    check(last().fresh == 0 and last().running and last().elapsed == 4242.5 and last().token == 1,
        "steady state passes back Pixera's fresh-start time")

    local sent = #P.tcCalls
    for _ = 1, 30 do pos = pos + 1 / 60; e:packet(enc.leader(1, pos)) end
    check(#P.tcCalls == sent, "while running, only the 1 s tick sends")

    pos = pos + 30 -- a jump (new live deck)
    e:packet(enc.leader(2, pos))
    check(last().fresh == 2 and last().running == false and last().token == 2, "jump: stop with a new token")
    for _ = 1, 3 do pos = pos + 1 / 60; e:packet(enc.leader(2, pos)) end
    check(last().fresh == 1 and last().running and last().token == 3 and last().elapsed == 0, "then a fresh start from the new time")

    -- The live deck's own packets say it stopped.
    e:packet(enc.deck(2, 10.0)); e:packet(enc.deck(2, 10.1)); e:packet(enc.deck(2, 10.2))
    for _ = 1, 8 do e:packet(enc.deck(2, 10.2)) end
    e:packet(enc.leader(2, pos))
    check(last().fresh == 2 and last().running == false and last().token == 4, "live deck stopped: timecode stops")

    -- Pixera refuses a fresh start (-1): retried on the next tick.
    P.tcReply = function() return -1 end
    e:packet(enc.deck(2, 10.3)); e:packet(enc.deck(2, 10.4))
    e:packet(enc.leader(2, pos + 0.1))
    check(last().fresh == 1, "fresh start sent")
    e:tick()
    check(last().fresh == 1 and last().token == 5, "refused: the fresh start is sent again, same token")
    P.tcReply = nil
    e:tick()
    e:tick()
    check(last().fresh == 0 and last().elapsed == 4242.5, "accepted on retry")

    -- -1 in the steady state turns into a stop.
    P.tcReply = function(c) return c.fresh == 0 and -1 or 0 end
    e:tick()
    e:tick()
    check(last().fresh == 2, "steady state refused: reported as stopped")
    P.tcReply = nil

    -- The leader goes quiet.
    local e2 = engineFor(P, { mode = "leader" })
    local p2 = 5.0
    for _ = 1, 3 do p2 = p2 + 1 / 60; e2:packet(enc.leader(1, p2)) end
    check(last().fresh == 1, "second engine running")
    for _ = 1, 5 do e2:watchdog() end
    check(last().fresh == 2 and last().running == false, "silent leader: timecode stops")
    check(last().format == 5, "default format 30 fps = code 5")

    e:release()
end

-- ── Properties ────────────────────────────────────────────────────────────
do
    local props = { Mode = "Cue per track", Decks = "1, 3", ["Live Deck Only"] = "true", ["Offset Frames"] = "-12",
        ["Resync Tolerance s"] = "0.25", ["Follow Pitch"] = false, ["On Track Change"] = "Pause", ["Leader Timeline"] = "",
        ["Leader Output"] = "Timeline", ["Timecode FPS"] = "29.97 DF" }
    local s = clx.engine.settingsFromProperties(function(k) return props[k] end)
    check(s.mode == "cue" and s.decks[1] and s.decks[3] and not s.decks[2], "mode and decks")
    check(s.liveDeckOnly == true and s.offsetFrames == -12 and s.toleranceSeconds == 0.25, "numbers and bools")
    check(s.followPitch == false and s.onTrackChange == "pause", "pitch and track change")
    check(s.leaderTimeline == "CLX Leader", "empty property falls back to the default")
    check(s.leaderOutput == "timeline" and s.timecodeFormat.code == 3, "leader output and drop frame")
    local d = clx.engine.settingsFromProperties(function() return nil end)
    check(d.mode == "timeline" and d.decks[4] and d.onTrackChange == "stop", "defaults")
    check(d.leaderOutput == "timecode" and d.timecodeFormat.code == 5, "default leader output: timecode input at 30")
    check(clx.engine.settingsFromProperties(function(k) return k == "Mode" and "Leader" or nil end).mode == "leader", "leader mode")
    check(clx.engine.settingsFromProperties(function(k) return k == "Timecode FPS" and "25" or nil end).timecodeFormat.code == 2, "25 fps")
end

-- ── The shipped actions, run as Pixera runs them ──────────────────────────
local function body(name)
    local f = assert(io.open("dist/actions/" .. name .. ".lua", "rb"))
    local s = f:read("a")
    f:close()
    return s
end

local ACTION_PARAMS = { receive = { "data" } }

-- A module object: actions are called as self.name(...), self() returns it.
local function makeModule(names)
    local module = setmetatable({}, { __call = function(self) return self end })
    for _, name in ipairs(names) do
        local args = { "self" }
        for _, p in ipairs(ACTION_PARAMS[name] or {}) do args[#args + 1] = p end
        local fn = assert(load("return function(" .. table.concat(args, ",") .. ")\n" .. body(name) .. "\nend", name))()
        module[name] = function(...) return fn(module, ...) end
    end
    return module
end

do
    local P = fakePixera()
    local tl = P.addTimeline("My Song", 30)
    local reports, timers, sockets = {}, {}, {}
    local properties = { Mode = "Timeline per track", ["Verbose Log"] = "true", Port = "3650", ["Adapter IP"] = "Any" }
    local root = {
        Pixera = P,
        Utils = {
            Timer = {
                setInterval = function(fn, ms) timers[#timers + 1] = { fn = fn, ms = ms, live = true }; return #timers end,
                clearInterval = function(id) timers[id].live = false end,
            },
            Network = { convertLocalAdapterEntry = function(v) return v == "Any" and "0.0.0.0" or v end },
        },
    }
    _G.pixc = {
        log = P.log,
        warn = P.log,
        report = function(v) reports[#reports + 1] = v end,
        callRefs = function() end,
        suppressCallRefs = function() end,
        getRoot = function() return root end,
    }
    _G.Pixera = P
    package.preload["pixcHelper"] = function()
        local H = {}
        H.__index = H
        function H.toBool(v, default)
            if type(v) == "boolean" then return v end
            if v == "true" or v == 1 then return true end
            if v == "false" or v == 0 then return false end
            return default
        end
        function H:getProperty(name, default)
            local v = properties[name]
            if v == nil then
                if default ~= nil then properties[name] = tostring(default) end
                return default
            end
            return v
        end
        function H:setProperty(name, v) properties[name] = v end
        function H:addEmptyPropertyIfMissing(name) if properties[name] == nil then properties[name] = "" end end
        _G.createPixcHelper = function() return setmetatable({}, H) end
        return true
    end
    package.preload["pixcNetwork"] = function()
        _G.createPixcNetwork = function()
            local n = { sent = {}, sentTo = {}, open = false }
            sockets[#sockets + 1] = n
            function n:configureUdp(destIp, destPort, adapter, port, recv, close)
                self.destIp, self.destPort, self.adapter, self.port, self.recv = destIp, destPort, adapter, port, recv
            end
            function n:enableBroadcast() self.broadcast = true end
            function n:enableReuseAddress() self.reuse = true end
            function n:joinMulticast(ip) self.group = ip end
            function n:setStatusCallbacks(log, lifecycle) self.lifecycle = lifecycle end
            function n:start() self.open = true; self.lifecycle(true) end
            function n:close() self.open = false end
            function n:send(msg) self.sent[#self.sent + 1] = msg end
            function n:sendTo(msg, ip, port) self.sentTo[#self.sentTo + 1] = { msg, ip, port } end
            return n
        end
        return true
    end

    local module = makeModule({ "init", "uninit", "receive", "join", "status", "rescan" })
    module.init()
    local net = sockets[1]
    check(module.engine ~= nil and module.engine.settings.mode == "timeline", "init builds the engine from properties")
    check(net.port == 3650 and net.adapter == "0.0.0.0" and net.destPort == 7000 and net.broadcast, "socket on the CLX port, joins to 7000")
    check(net.group == "239.0.0.1", "joins the CLX multicast group")
    check(net.sent[1] == "\x09", "init broadcasts a join")
    check(#timers == 2 and timers[1].ms == 100 and timers[2].ms == 1000, "watchdog and timecode timers")

    net.recv(nil, enc.meta(1, "My Song"), "10.0.0.5", 50000)
    check(net.sentTo[1] and net.sentTo[1][1] == "\x09" and net.sentTo[1][2] == "10.0.0.5" and net.sentTo[1][3] == 7000,
        "a new sender gets a join")
    for i = 1, 30 do net.recv(nil, enc.deck(1, i / 60), "10.0.0.5"); P.tick(1 / 60) end
    check(#net.sentTo == 1, "one join per sender")
    check(tl.mode == 1, "packets from the socket drive the timeline")
    net.recv(nil, "\x01\xde\xff", "10.0.0.5") -- malformed: dropped quietly
    module.receive(enc.deck(1, 0.6))           -- the alternative input still works
    for _ = 1, 5 do timers[1].fn() end
    check(tl.mode == 2, "watchdog timer stops a silent deck")

    local text = module.status()
    check(text:find("deck 1: \"My Song\"", 1, true) ~= nil and text:find("senders: 10.0.0.5", 1, true) ~= nil, "status")
    module.join()
    check(net.sent[2] == "\x09" and net.sentTo[2][2] == "10.0.0.5", "join action broadcasts and asks known senders")
    module.rescan()
    check(module.engine.followers[1] ~= nil, "rescan rebinds decks")

    module.init() -- re-init: closes the old socket and timers first
    check(not net.open and not timers[1].live and not timers[2].live, "re-init closes the old socket and timers")
    check(tl.mode == 3, "re-init releases timelines")
    check(sockets[2].open and #timers == 4, "and opens new ones")

    properties.Mode = "Leader"
    module.init()
    local n3 = sockets[3]
    local pos = 10
    for _ = 1, 3 do pos = pos + 1 / 60; n3.recv(nil, enc.leader(1, pos), "10.0.0.9") end
    check(P.tcCalls[#P.tcCalls].fresh == 1, "leader mode feeds the timecode input from the socket")
    timers[#timers].fn()
    check(P.tcCalls[#P.tcCalls].fresh == 0, "1 s timer re-sends")
    module.uninit()
    check(module.engine == nil and not n3.open and P.tcCalls[#P.tcCalls].fresh == 2, "uninit stops timecode and closes")

    -- The installer: properties, then one dynamic rebuild with the actions.
    properties = { Mode = "Leader" }
    local rebuilt
    local installer = makeModule({})
    local f = assert(io.open("dist/install.lua", "rb"))
    local src = f:read("a")
    f:close()
    installer.dynamicRebuildFromDescriptions = function(json) rebuilt = json end
    assert(load("return function(self)\n" .. src .. "\nend"))()(installer)
    check(properties.Mode == "Leader" and properties["Show Timeline"] == "CLX Show" and properties.Port == "3650",
        "installer keeps set properties and fills the rest")
    check(type(rebuilt) == "string" and rebuilt:find('"name": "receive"', 1, true) ~= nil, "installer creates the actions")
    local out = assert(io.open("tests/.installer-actions.json", "wb"))
    out:write(rebuilt)
    out:close()
end

print(string.format("%d checks, %s", checks, failures == 0 and "all passed" or (failures .. " FAILED")))
os.exit(failures == 0 and 0 or 1)
