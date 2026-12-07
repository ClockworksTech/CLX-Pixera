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
--@BUNDLE@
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
