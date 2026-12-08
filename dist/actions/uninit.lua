-- uninit: stop receiving and close the waveform web view. Followed timelines are left paused or stopped, and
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
if self.web ~= nil then
    self.web:close()
    self.web = nil
end
if self.http ~= nil then
    self.http:close()
    self.http = nil
end
self.webUrl = nil
if self.engine ~= nil then
    self.engine:release()
    self.engine = nil
end
self.isInit = false
self.lockInit = false
pixc.report(false)
