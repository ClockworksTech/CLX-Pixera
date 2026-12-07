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
