-- receive(data): an alternative input. Connect another module's receive
-- action here (e.g. a Udp module) instead of using the built-in socket.
pixc.suppressCallRefs()
if self.handlePacket ~= nil then
    self.handlePacket(data, nil)
end
