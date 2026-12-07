-- rescan: look timelines and cues up again (after renaming or adding them).
if self.engine ~= nil then
    self.engine:rescan()
    pixc.log("CLX: rescanned timelines and cues")
end
