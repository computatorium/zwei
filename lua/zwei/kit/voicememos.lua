local u = require("zwei.kit").util

local ID <const> = "com.apple.VoiceMemos"

return {
  name = "voicememos", title = "Voice Memos", app = ID, summary = "Open Voice Memos or start a recording",
  actions = {
    { "open", "Open Voice Memos", run = function() u.open(ID) end },
    { "record", "New Recording", needs = "perm:accessibility",
      run = function()
        local a = zwei.app.open(ID) or zwei.app.find(ID)
        zwei.wait(0.8)
        a = zwei.app.find(ID) or a
        if not a then error("Voice Memos didn't open", 0) end
        a:focus()
        a:click { "File", "New Recording" }
      end },
  },
}
