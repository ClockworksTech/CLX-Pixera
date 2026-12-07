-- uninit: stop receiving. Followed timelines are left paused or stopped, and
-- the timecode input is told playback stopped.
local root = pixc.getRoot()
if self.watchdogTimer ~= nil then
    root.Utils.Timer.clearInterval(self.watchdogTimer)
    self.watchdogTimer = nil
end
if self.tickTimer ~= nil then
    root.Utils.Timer.clearInterval(self.tickTimer)
    self.tickTimer = nil
end
if self.network ~= nil then
    self.network:close()
    self.network = nil
end
if self.engine ~= nil then
    self.engine:release()
    self.engine = nil
end
self.isInit = false
self.lockInit = false
pixc.report(false)
