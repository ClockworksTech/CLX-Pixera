-- status: what the module hears and what it drives.
local text = self.engine ~= nil and self.engine:status() or "not running: run init"
if self.engine ~= nil then
    local sources = {}
    for ip in pairs(self.sources or {}) do sources[#sources + 1] = ip end
    text = text .. "\nsenders: " .. (#sources > 0 and table.concat(sources, ", ") or "none yet")
        .. (self.connected == false and "\nsocket: closed" or "")
        .. (self.webUrl and ("\nwaveform view: " .. self.webUrl .. (self.webOpen == false and " (not open)" or "")) or "")
end
pixc.log(text)
pixc.report(text)
return text
