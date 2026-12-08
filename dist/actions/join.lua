-- join: ask every CLX sender to resend its decks' titles now (also done on
-- init and whenever a new sender is heard), and ask again for any waveform
-- still missing.
if self.network ~= nil then
    self.network:send(self.clx.clx.JOIN_PACKET)
    for ip in pairs(self.sources or {}) do
        self.network:sendTo(self.clx.clx.JOIN_PACKET, ip, 7000)
    end
end
if self.engine ~= nil then
    self.engine.waves:retry()
end
