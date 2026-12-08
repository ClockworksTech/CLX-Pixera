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
    check(clx.clx.decode("\x05" .. enc.encode(enc.map({ { "Type", "beatgrid" }, { "Data", enc.bin("x") } }))) == nil, "beat grid fragment ignored")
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

-- ── Waveforms ─────────────────────────────────────────────────────────────
do
    local W, md5 = clx.waveform, clx.md5
    check(md5.hex("") == "d41d8cd98f00b204e9800998ecf8427e" and md5.hex("abc") == "900150983cd24fb0d6963f7d28e17f72",
        "md5 test vectors")
    check(md5.hex(string.rep("x", 56)) == "668a72d5ba17f08e62dabcafad6db14b"
        and md5.hex(string.rep("1234567890", 8)) == "57edf4a22be3c955ac49da2e2107b67a", "md5 across a block boundary")
    check(W.trackHash("") == "" and W.trackHash("abc") == md5.hex("abc"), "track hash is the title's md5")

    local b64 = { [""] = "", f = "Zg==", fo = "Zm8=", foo = "Zm9v", foob = "Zm9vYg==", fooba = "Zm9vYmE=", foobar = "Zm9vYmFy" }
    local ok = true
    for k, v in pairs(b64) do ok = ok and W.base64(k) == v end
    check(ok, "base64 test vectors")
    local function unbase64(t)
        local map = {}
        for i = 1, 64 do map[("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"):sub(i, i)] = i - 1 end
        local out, bits, n = {}, 0, 0
        for c in t:gmatch("[^=]") do
            bits = (bits << 6) | map[c]; n = n + 6
            if n >= 8 then n = n - 8; out[#out + 1] = string.char((bits >> n) & 255) end
        end
        return table.concat(out)
    end
    local blob = {}
    for i = 1, 5000 do blob[i] = string.char((i * 7919) % 256) end
    blob = table.concat(blob)
    check(unbase64(W.base64(blob)) == blob and unbase64(W.base64(blob:sub(2))) == blob:sub(2), "base64 round trip")

    local hash = md5.hex("My Song")
    check(W.normalizeHash(hash:upper() .. "\0\0") == hash and W.normalizeHash("xyz") == "" and W.normalizeHash({ n = 0 }) == "",
        "hash normalised")

    -- An .rwf, its payload and its fragments.
    local rwf = enc.rwf(1000, 2, function(p, c) return -(p % 100), p % 100 + c end, true)
    local info = W.parseRwf(rwf)
    check(info and info.length == 1000 and info.channels == 2 and near(info.duration, 10), "rwf header")
    check(W.parseRwf(rwf:sub(1, 100)) == nil and W.parseRwf("short") == nil, "truncated rwf refused")
    local payload = enc.waveformPayload(hash, rwf)
    local frags = enc.fragments(hash, payload, 1200)
    local p1 = clx.clx.decode(frags[1])
    check(p1 and p1.kind == "fragment" and p1.type == "waveform" and p1.hash == hash and p1.order == 0
        and p1.totalPackets == #frags and p1.total == #payload, "fragment decoded (array hash)")
    check(clx.clx.decode(enc.fragments(hash, payload, 1200, { binHash = true })[2]).hash == hash, "fragment decoded (bin hash)")

    local function feed(r, source, packets, order)
        local out
        for _, i in ipairs(order) do
            out = r:add(source, clx.clx.decode(packets[i]), 0) or out
        end
        return out
    end
    local all, reversed = {}, {}
    for i = 1, #frags do all[i] = i; reversed[i] = #frags + 1 - i end
    check(feed(W.Reassembler(), "a", frags, all) == payload, "in-order reassembly")
    check(feed(W.Reassembler(), "a", frags, reversed) == payload, "out-of-order reassembly")
    local dup = { 1, 1, 2 }
    for i = 2, #frags do dup[#dup + 1] = i end
    check(feed(W.Reassembler(), "a", frags, dup) == payload, "duplicates ignored")
    local missing = {}
    for i = 2, #frags do missing[#missing + 1] = i end
    check(feed(W.Reassembler(), "a", frags, missing) == nil, "incomplete transfer gives nothing")
    local old = enc.fragments(hash, enc.waveformPayload(hash, rwf .. "x"), 1200)
    local r = W.Reassembler()
    r:add("a", clx.clx.decode(old[1]), 0)
    check(feed(r, "a", frags, all) == payload and r.count == 0, "a different attempt restarts instead of splicing")
    local legacy = enc.fragments(hash, payload, 1200, { noTotalPackets = true })
    check(feed(W.Reassembler(), "a", legacy, reversed) == payload, "senders without TotalPackets complete on the byte total")
    r = W.Reassembler()
    r:add("a", clx.clx.decode(frags[1]), 0)
    r:add("b", clx.clx.decode(frags[2]), 0)
    check(r.count == 2, "two senders kept apart")
    r:add("c", clx.clx.decode(frags[1]), W.TRANSFER_TIMEOUT_MS)
    check(r.count == 1, "stale transfers expire")
    check(W.decodePayload(payload).hash == hash and W.decodePayload(payload).data == rwf, "payload decoded")

    -- The store: requests, arrival, playing, eviction.
    local st = W.Store(true)
    st:onMeta({ deck = 2, title = "My Song", artist = "Someone" }, "10.0.0.5")
    local req = st:tick(100)
    check(#req == 1 and req[1].ip == "10.0.0.5" and req[1].deck == 2 and req[1].packet == "\x03\x02",
        "a new track asks its sender for the waveform")
    check(#st:tick(100) == 0, "not again straight away")
    for _ = 1, 50 do st:tick(100) end
    check(st.decks[2].requests == 2, "asks again after 5 s")
    for _ = 1, 400 do st:tick(100) end
    check(st.decks[2].requests == W.MAX_REQUESTS, "gives up after a few tries")
    st:retry()
    check(#st:tick(100) == 1, "retry asks again")
    for i = 1, #frags do st:onFragment("10.0.0.5", clx.clx.decode(frags[i])) end
    check(st.waveforms[hash] ~= nil and st.received == 1, "waveform stored")
    for _ = 1, 60 do check(#st:tick(100) == 0, "no requests once it's here") end
    check(st:base64(hash) == W.base64(rwf), "served as base64")

    local other = enc.rwf(10, 1, function() return -1, 1 end)
    for i, f in ipairs(enc.fragments(hash, enc.waveformPayload(hash, other), 1200)) do
        st:onFragment("10.0.0.5", clx.clx.decode(f))
    end
    check(st.waveforms[hash].data == rwf, "a repeat doesn't replace the waveform")
    for i, f in ipairs(enc.fragments(hash, enc.waveformPayload(hash, other, true), 1200)) do
        st:onFragment("10.0.0.5", clx.clx.decode(f))
    end
    check(st.waveforms[hash].data == other and st.waveforms[hash].base64 == nil, "Replace does")

    local small = enc.rwf(4, 1, function() return -1, 1 end)
    for i = 1, W.MAX_WAVEFORMS + 4 do
        local h = md5.hex("track " .. i)
        st:tick(100)
        for _, f in ipairs(enc.fragments(h, enc.waveformPayload(h, small), 1200)) do st:onFragment("x", clx.clx.decode(f)) end
    end
    check(st.count == W.MAX_WAVEFORMS and st.waveforms[hash] ~= nil, "eviction keeps the deck's waveform")
    check(st.waveforms[md5.hex("track 1")] == nil and st.waveforms[md5.hex("track " .. (W.MAX_WAVEFORMS + 4))] ~= nil,
        "and drops the oldest others")

    for i = 1, 3 do st:onDeck({ deck = 2, position = i / 60, length = 200, pitch = 1.02, ord = i }) end
    check(st.decks[2].playing and near(st.decks[2].pitch, 1.02) and st.decks[2].length == 200, "deck playing")
    st:onDeck({ deck = 2, position = 3 / 60, ord = 3 })
    check(st.decks[2].playing, "a mirrored packet doesn't stop it")
    for _ = 1, 5 do st:tick(100) end
    check(not st.decks[2].playing, "silence stops it")

    local off = W.Store(false)
    off:onMeta({ deck = 1, title = "x" }, "10.0.0.5")
    check(#off:tick(100) == 0, "no requests with the web view off")

    -- Through the engine, as the module feeds it.
    local P = fakePixera()
    local e = engineFor(P, { mode = "leader" })
    e:packet(enc.meta(1, "My Song"), "10.0.0.7")
    check(e.waves.decks[1].source == "10.0.0.7" and e.waves.decks[1].hash == hash, "engine passes meta to the store")
    for _, f in ipairs(frags) do e:packet(f, "10.0.0.7") end
    check(e.waves.waveforms[hash] ~= nil, "engine passes fragments to the store")
    check(e:status():find("waveforms: 1 received", 1, true) ~= nil, "status counts waveforms")

    -- The web routes.
    local web = clx.web
    local page = web.page(clx.page, { version = "t", decks = { 1, 2 } })
    check(page:find('var CONFIG = {"decks":[1,2],"version":"t"};', 1, true) ~= nil, "page carries the module's settings")
    local status, kind, body = web.handle("GET", "/", e, page, "t")
    check(status == 200 and kind:find("text/html", 1, true) and body == page, "/ serves the page")
    check(select(3, web.handle("GET", "/index.html?deck=1", e, page)) == page, "query strings ignored")
    status, kind, body = web.handle("GET", "/state", e, page, "t")
    check(status == 200 and kind == "application/json" and body:find('"title":"My Song"', 1, true)
        and body:find('"waveform":true', 1, true) and body:find('"hash":"' .. hash .. '"', 1, true)
        and body:find('"version":"t"', 1, true), "/state")
    check(select(3, web.handle("GET", "http://10.0.0.1:3651/waveform/" .. hash:upper(), e, page)) == W.base64(rwf),
        "/waveform/<hash>")
    check(select(3, web.handle("GET", "/waveform/" .. md5.hex("nope"), e, page)) == "", "missing waveform is empty")
    check(web.handle("GET", "/nope", e, page) == 404 and web.handle("POST", "/state", e, page) == 405, "other requests refused")
    check(web.json({ a = "q\"\n\1", b = { 1, 2.5, true }, c = {} }) == '{"a":"q\\"\\u000a\\u0001","b":[1,2.5,true],"c":[]}'
        and web.json(0 / 0) == "0", "json")

    -- Real waveforms, when CLX_RWF_DIR points at a cache of .rwf files.
    local dir = os.getenv("CLX_RWF_DIR")
    if dir then
        local list = io.popen('ls "' .. dir .. '"/*.rwf 2>/dev/null')
        local n, good = 0, 0
        for path in list:lines() do
            local f = io.open(path, "rb")
            local data = f:read("a")
            f:close()
            n = n + 1
            local h = path:match("(%x+)%.rwf$")
            local frs = enc.fragments(h, enc.waveformPayload(h, data), 1400)
            local s2 = W.Store(true)
            for i = #frs, 1, -1 do s2:onFragment("ip", clx.clx.decode(frs[i])) end
            if s2.waveforms[h] and s2.waveforms[h].data == data and unbase64(s2:base64(h)) == data then good = good + 1 end
        end
        list:close()
        check(n > 0 and good == n, "every real .rwf reassembles, parses and encodes (" .. good .. "/" .. n .. ")")
    end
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
    local properties = { Mode = "Timeline per track", ["Verbose Log"] = "true", Port = "3650", ["Adapter IP"] = "Any",
        ["Web Port"] = "0" }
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
            -- The TCP server side, as Pixera's HttpServer module uses it.
            function n:configureTcpServer(adapter, port, recv, accept, close)
                self.tcp, self.adapter, self.port = true, adapter, port
            end
            function n:setDestinationFunction(instance, name) self.destination = { instance, name } end
            function n:getSocket(id) return { id = id } end
            n.responses = {}
            function n:sendOverConnection(socket, msg) self.responses[#self.responses + 1] = { socket.id, msg } end
            return n
        end
        return true
    end
    local https = {}
    package.preload["pixcProtocolHttp"] = function()
        _G.createPixcProtocolHttp = function()
            local h = { instance = { parser = true } }
            https[#https + 1] = h
            function h:setStatusCallbacks(log) end
            function h:configureServer() self.server = true end
            function h:create() self.created = true end
            function h:setHttpCallback(fn) self.callback = fn end
            function h:getInstance() return self.instance end
            function h:buildHttpResponse(code, kind, content, cors) return code .. " " .. kind .. "\n\n" .. content end
            function h:clearQueue() end
            function h:close() self.closed = true end
            return h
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

    -- The waveform web view.
    properties.Mode = "Timeline per track"
    properties["Web Port"] = "3651"
    module.init()
    local udp, webNet = sockets[#sockets - 1], sockets[#sockets]
    local http = https[#https]
    check(webNet.tcp and webNet.port == 3651 and webNet.adapter == "0.0.0.0" and webNet.open, "web server on the Web Port")
    check(http.server and http.created and webNet.destination[1] == http.instance and webNet.destination[2] == "addInputData",
        "requests go through Pixera's HTTP parser")
    local hash = clx.md5.hex("My Song")
    udp.recv(nil, enc.meta(1, "My Song"), "10.0.0.5")
    timers[#timers - 1].fn()
    local asked = {}
    for _, m in ipairs(udp.sentTo) do if m[1] == "\x03\x01" then asked[#asked + 1] = m[2] .. ":" .. m[3] end end
    check(asked[1] == "10.0.0.5:7000" and asked[2] == "10.0.0.5:3650", "watchdog asks the sender for deck 1's waveform")
    local rwf = enc.rwf(500, 1, function(p) return -(p % 50), p % 50 end)
    for _, f in ipairs(enc.fragments(hash, enc.waveformPayload(hash, rwf), 1400)) do udp.recv(nil, f, "10.0.0.5") end
    local hdl = { getHandleInt = function() return 7 end }
    http.callback(hdl, { method = "GET", uri = "/state" })
    local res = webNet.responses[#webNet.responses]
    check(res[1] == 7 and res[2]:find("^200 application/json") and res[2]:find('"waveform":true', 1, true),
        "/state answered on the request's connection")
    http.callback(hdl, { method = "GET", uri = "/waveform/" .. hash })
    check(webNet.responses[#webNet.responses][2] == "200 text/plain\n\n" .. clx.waveform.base64(rwf), "/waveform answered")
    http.callback(hdl, { method = "GET", uri = "/?deck=1" })
    check(webNet.responses[#webNet.responses][2]:find("<canvas", 1, true) ~= nil, "/ answered with the page")
    check(module.status():find("waveform view: http://<this machine>:3651/", 1, true) ~= nil, "status shows the address")
    module.uninit()
    check(not webNet.open and http.closed and module.webUrl == nil, "uninit closes the web view")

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
