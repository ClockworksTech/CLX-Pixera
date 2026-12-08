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
