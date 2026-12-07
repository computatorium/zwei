local u = require("zwei.kit").util

local ID <const> = "com.1password.1password"

local function op(args)
  table.insert(args, 1, "op")
  return u.sh(args, { timeout = 30 })
end

return {
  name = "onepassword", title = "1Password", app = ID, cli = "op", url = "https://1password.com/downloads/mac/",
  summary = "Items, passwords and codes through the op CLI",
  actions = {
    { "open", "Open 1Password", run = function() u.open(ID) end },
    { "get", "Get Field", needs = "cli:op", returns = "field value",
      params = { { "item", "string", hint = "name or id" }, { "field", "string", default = "password" } },
      run = function(p) return op { "item", "get", p.item, "--fields", "label=" .. p.field, "--reveal" } end },
    { "otp", "One-Time Code", needs = "cli:op", params = { { "item", "string" } }, returns = "current code",
      run = function(p) return op { "item", "get", p.item, "--otp" } end },
    { "read", "Read Reference", needs = "cli:op", params = { { "ref", "string", "Reference", hint = "op://vault/item/field" } },
      returns = "secret value", run = function(p) return op { "read", p.ref } end },
  },
  sources = {
    { "items", "Items", needs = "cli:op", params = { { "vault", "string", opt = true } },
      returns = "{id, title, category, vault, urls}", ttl = 300,
      run = function(p)
        local args = { "item", "list", "--format", "json" }
        if p.vault then args[#args + 1] = "--vault=" .. p.vault end
        return zwei.json.decode(op(args)) or {}
      end,
      item = function(it)
        local copy = function(field) return function()
          zwei.go(function()
            zwei.clip.set(op { "item", "get", it.id, "--fields", "label=" .. field, "--reveal" }, { transient = true })
            zwei.toast("Copied " .. field)
          end)
        end end
        return {
          title = it.title, subtitle = (it.vault or {}).name, icon = "symbol:key", action = "Copy Password",
          run = copy("password"),
          actions = {
            { "Copy Username", key = "cmd+u", icon = "symbol:person", run = copy("username") },
            { "Copy Code", key = "cmd+o", icon = "symbol:clock", run = function()
              zwei.go(function() zwei.clip.set(op { "item", "get", it.id, "--otp" }, { transient = true }) end)
            end },
          },
        }
      end },
  },
}
