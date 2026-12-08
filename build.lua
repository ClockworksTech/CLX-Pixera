-- Builds dist/ from src/:
--   dist/CLX.json         the Pixera Control module, to import into the Control tab
--   dist/install.lua      fallback: one action that creates the properties and actions
--   dist/actions/*.lua    the action bodies, for pasting by hand
--   dist/clx_bundle.lua   every Lua module in one chunk (embedded by init; loaded by the tests)
--
--   lua build.lua

local VERSION = "0.3.0"
local REPO = "https://github.com/ClockworksTech/CLX-Pixera"
local MODULES = { "msgpack", "md5", "waveform", "clx", "engine", "pixera", "web" }

local function read(path)
    local f = assert(io.open(path, "rb"))
    local s = f:read("a")
    f:close()
    return s
end

local function write(path, s)
    local f = assert(io.open(path, "wb"))
    f:write(s)
    f:close()
end

-- ── bundle ────────────────────────────────────────────────────────────────
local parts = {
    "-- CLX for Pixera " .. VERSION .. " (built from src/ by build.lua; don't edit)\n",
    "local __modules, __loaded = {}, {}\n",
    "local function require(name)\n",
    "    if __loaded[name] == nil then __loaded[name] = __modules[name]() end\n",
    "    return __loaded[name]\n",
    "end\n",
}
-- A long string that `s` can't close early.
local function longString(s)
    local level = 1
    while s:find("]" .. string.rep("=", level) .. "]", 1, true) do level = level + 1 end
    return "[" .. string.rep("=", level) .. "[\n" .. s .. "]" .. string.rep("=", level) .. "]"
end

for _, name in ipairs(MODULES) do
    parts[#parts + 1] = "__modules[\"" .. name .. "\"] = function()\n" .. read("src/" .. name .. ".lua") .. "end\n"
end
-- The web view's page, filled in by web.page().
parts[#parts + 1] = "__modules[\"page\"] = function() return " .. longString(read("src/page.html")) .. " end\n"
parts[#parts + 1] = "return { version = \"" .. VERSION .. "\", msgpack = require(\"msgpack\"), clx = require(\"clx\"),\n"
parts[#parts + 1] = "    engine = require(\"engine\"), pixera = require(\"pixera\"), waveform = require(\"waveform\"),\n"
parts[#parts + 1] = "    md5 = require(\"md5\"), web = require(\"web\"), page = require(\"page\") }\n"
local bundle = table.concat(parts)
assert(load(bundle, "bundle"))
os.execute("mkdir -p dist/actions")
write("dist/clx_bundle.lua", bundle)

-- ── actions ───────────────────────────────────────────────────────────────
local function options(list)
    local quoted = {}
    for i, v in ipairs(list) do quoted[i] = string.format("%q", v) end
    return "return { " .. table.concat(quoted, ", ") .. " }\n"
end

local TIMELINE_NAMES = [[
local api = Pixera or pixc.getRoot().Pixera
local names = {}
for _, t in pairs(api.Timelines.getTimelines() or {}) do
    names[#names + 1] = t.getName()
end
return names
]]

-- name, params, body source (file in src/actions or inline), slot style, folder
local ACTIONS = {
    { "init", {}, "init", "leftIn;rightNone" },
    { "uninit", {}, "uninit", "leftIn;rightNone" },
    { "join", {}, "join", "leftIn;rightNone" },
    { "status", {}, "status", "leftIn;rightOut" },
    { "rescan", {}, "rescan", "leftIn;rightNone" },
    { "receive", { { "data", "string" } }, "receive", "leftIn;rightNone" },
    { "modes", {}, options({ "Leader", "Timeline per track", "Cue per track" }), "leftNone;rightNone", "Internal" },
    { "leaderOutputs", {}, options({ "Timecode Input", "Timeline" }), "leftNone;rightNone", "Internal" },
    { "timecodeRates", {}, options({ "24", "25", "29.97 DF", "30" }), "leftNone;rightNone", "Internal" },
    { "trackChange", {}, options({ "Stop", "Pause" }), "leftNone;rightNone", "Internal" },
    { "timelines", {}, TIMELINE_NAMES, "leftNone;rightNone", "Internal" },
}

local bodies = {}
for _, a in ipairs(ACTIONS) do
    local body = a[3]
    if not body:find("\n") then
        body = read("src/actions/" .. body .. ".lua")
        local i = body:find("--@BUNDLE@", 1, true)
        if i then
            body = body:sub(1, i - 1) .. bundle .. body:sub(i + #"--@BUNDLE@")
        end
    end
    -- Each body must compile as a function body with `self` and its params.
    local params = { "self" }
    for _, p in ipairs(a[2]) do params[#params + 1] = p[1] end
    assert(load("return function(" .. table.concat(params, ",") .. ")\n" .. body .. "\nend", a[1]))
    bodies[a[1]] = body
    if not a[5] then
        write("dist/actions/" .. a[1] .. ".lua", body)
    end
end

-- ── properties ────────────────────────────────────────────────────────────
-- name, default, type hint, options source
local PROPERTIES = {
    { "Auto Init", "true", "bool" },
    { "Mode", "Timeline per track", "string", "self.Internal.modes" },
    { "Leader Output", "Timecode Input", "string", "self.Internal.leaderOutputs" },
    { "Timecode FPS", "30", "string", "self.Internal.timecodeRates" },
    { "Leader Timeline", "CLX Leader", "string", "self.Internal.timelines" },
    { "Show Timeline", "CLX Show", "string", "self.Internal.timelines" },
    { "Decks", "1,2,3,4", "string" },
    { "Live Deck Only", "false", "bool" },
    { "Offset Frames", "0", "number" },
    { "Resync Tolerance s", "0.1", "number" },
    { "Follow Pitch", "true", "bool" },
    { "On Track Change", "Stop", "string", "self.Internal.trackChange" },
    { "Port", "3650", "number" },
    { "Adapter IP", "Any", "string", "Utils.Network.getLocalAdapterEntries" },
    { "Multicast", "true", "bool" },
    { "Web Port", "3651", "number" },
    { "Verbose Log", "false", "bool" },
}

-- ── JSON ──────────────────────────────────────────────────────────────────
local function json(v, indent)
    indent = indent or ""
    local t = type(v)
    if t == "string" then
        return '"' .. v:gsub('[%c"\\]', function(c)
            local map = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }
            return map[c] or string.format("\\u%04x", c:byte())
        end) .. '"'
    elseif t == "number" or t == "boolean" then
        return tostring(v)
    elseif t == "table" then
        local inner = indent .. " "
        if next(v) == nil then
            return "{}"
        end
        if v[1] ~= nil then
            local out = {}
            for i, x in ipairs(v) do out[i] = inner .. json(x, inner) end
            return "[\n" .. table.concat(out, ",\n") .. "\n" .. indent .. "]"
        end
        local keys = {}
        for k in pairs(v) do keys[#keys + 1] = k end
        table.sort(keys)
        local out = {}
        for i, k in ipairs(keys) do out[i] = inner .. json(k) .. ": " .. json(v[k], inner) end
        return "{\n" .. table.concat(out, ",\n") .. "\n" .. indent .. "}"
    end
    error("can't encode " .. t)
end

local function actionJson(a, path)
    local params = {}
    for _, p in ipairs(a[2]) do params[#params + 1] = { name = p[1], type = p[2] } end
    local entry = { body = bodies[a[1]], kind = "func", name = a[1], path = path, slotStyle = a[4] }
    if #params > 0 then entry.params = params end
    return entry
end

-- The module file, in the format of Pixera's own library modules.
local api, internal = {}, {}
for _, a in ipairs(ACTIONS) do
    if a[5] == "Internal" then
        internal[#internal + 1] = actionJson(a, "CLX.Internal." .. a[1])
    else
        api[#api + 1] = actionJson(a, "CLX." .. a[1])
    end
end
api[#api + 1] = { kind = "ns", name = "Internal", elems = internal }

local properties = {}
for _, p in ipairs(PROPERTIES) do
    local entry = { name = p[1], cont = p[2], typeHint = p[3] }
    if p[4] then entry.optionsSourceFunc = p[4] end
    if p[1] ~= "Auto Init" then entry.optionsAction = "self.init" end
    properties[#properties + 1] = entry
end
for _, p in ipairs({
    { "Description", "Drives Pixera timelines from Clockworks CLX: follow the Viewer's leader show time through "
        .. "Pixera's timecode input, a timeline per track, or a cue per track. Set Mode, then run init. "
        .. "Shows each deck's waveform at http://<this machine>:<Web Port>/ for an IFrame element.", "string" },
    { "Help", REPO, "url" },
    { "Author", "Clockworks", "string" },
    { "Version", VERSION, "string" },
}) do
    properties[#properties + 1] = { name = p[1], cont = p[2], typeHint = p[3], readOnly = true }
end

local module = {
    api = api,
    canHaveExternalConnections = false,
    category = "Custom",
    cjv = { h = 200.0, page = "Page 1", w = 200.0, x = 200.0, y = 200.0 },
    definedExternally = false,
    hasExternalConnection = 0,
    hostInfo = { systemType = "" },
    libraryExportPath = "",
    name = "CLX",
    properties = properties,
    separateCode = false,
    uiUrl = "",
}
write("dist/CLX.json", json(module) .. "\n")

-- ── installer ─────────────────────────────────────────────────────────────
local descriptions = {}
for _, a in ipairs(ACTIONS) do
    if not a[5] then
        local d = actionJson(a, nil)
        d.path = nil
        d.attKind = "standard"
        d.result = {}
        if d.params == nil then d.params = {} end
        descriptions[#descriptions + 1] = d
    end
end
-- `params` must be a JSON array even when empty.
local actionsJson = json(descriptions):gsub('"params": {}', '"params": []')

local level = 1
while actionsJson:find("]" .. string.rep("=", level) .. "]", 1, true) do level = level + 1 end
local open, close = "[" .. string.rep("=", level) .. "[", "]" .. string.rep("=", level) .. "]"

local propertyLines = {}
for _, p in ipairs(PROPERTIES) do
    propertyLines[#propertyLines + 1] = string.format("    { %q, %q },", p[1], p[2])
end

local installer = [[
-- CLX for Pixera ]] .. VERSION .. [[ installer, for when importing dist/CLX.json isn't possible.
-- Paste into an action of an empty module named CLX and run it once. It adds
-- the properties (keeping any already set) and creates the actions. Then
-- delete this action, set the properties and run init.
if self.helper == nil then
    require "pixcHelper"
    self.helper = createPixcHelper(pixc, self())
end
local properties = {
]] .. table.concat(propertyLines, "\n") .. [[

}
for _, p in ipairs(properties) do
    self.helper:addEmptyPropertyIfMissing(p[1])
    local v = self.helper:getProperty(p[1])
    if v == nil or v == "" then
        self.helper:setProperty(p[1], p[2])
    end
end
local actions = ]] .. open .. "\n" .. actionsJson .. "\n" .. close .. [[

self().dynamicRebuildFromDescriptions(actions, "", "(.*)")
pixc.log("CLX: installed ]] .. VERSION .. [[; set the properties, then run init")
]]
assert(load("return function(self)\n" .. installer .. "\nend", "install"))
write("dist/install.lua", installer)

print(string.format("built %s: CLX.json %d bytes, installer %d bytes", VERSION, #json(module), #installer))
