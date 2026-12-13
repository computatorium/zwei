local u = require("zwei.kit").util

local ID <const> = "com.apple.Passwords"

return {
  name = "passwords", title = "Passwords", app = ID, summary = "Open Passwords or add a verification code",
  actions = {
    { "open", "Open Passwords", run = function() u.open(ID) end },
    { "otp", "Add Verification Code", params = { { "url", "url", hint = "otpauth:// link", secret = true } },
      run = function(p) u.open(ID, p.url) end },
  },
}
