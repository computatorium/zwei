local u = require("zwei.kit").util

local ID <const> = "com.1password.1password"
local ICONS <const> = { LOGIN = "symbol:key", PASSWORD = "symbol:key", CREDIT_CARD = "symbol:creditcard",
                        SECURE_NOTE = "symbol:note.text", IDENTITY = "symbol:person.text.rectangle",
                        API_CREDENTIAL = "symbol:curlybraces", SSH_KEY = "symbol:terminal", SERVER = "symbol:server.rack",
                        DATABASE = "symbol:cylinder", WIRELESS_ROUTER = "symbol:wifi" }
local account

local function op(args)
  table.insert(args, 1, "op")
  local r = zwei.proc.run(args, { timeout = 30 })
  if not r.ok then error(zwei.str.trim(r.stderr), 0) end
  return (r.stdout:gsub("\n$", ""))
end

-- Secrets go to the clipboard only: transient and concealed so clipboard history skips them, cleared after a while.
local function secret(get, what, paste)
  if zwei.headless then error("Use the Zwei app to copy a secret", 0) end
  zwei.go(function()
    local ok, v = pcall(get)
    if not ok or not v or v == "" then
      return zwei.toast(ok and ("This item has no " .. what) or tostring(v), { kind = "error", icon = "symbol:key" })
    end
    if not zwei.clip.copy(v, { concealed = true, clear = tonumber(zwei.option.get("passwords.clear_after", 30)), paste = paste,
                             toast = what, icon = "symbol:key" }) then
      zwei.toast("Could not " .. (paste and "paste " or "copy ") .. what, { kind = "error", icon = "symbol:key" })
    end
  end)
end

local function field(id, label) return function() return op { "item", "get", id, "--fields", "label=" .. label, "--reveal" } end end

local function open_item(it)
  if not account then
    local ok, me = pcall(op, { "whoami", "--format", "json" })
    account = ok and (zwei.json.decode(me) or {}).account_uuid or nil
  end
  if not account then return u.open(ID) end
  zwei.open(zwei.url.build("onepassword://view-item/", { a = account, v = (it.vault or {}).id, i = it.id }))
end

local function join(...)
  local out = {}
  for i = 1, select("#", ...) do
    local v = select(i, ...)
    if v and v ~= "" then out[#out + 1] = v end
  end
  return table.concat(out, " · ")
end

local function website(it)
  for _, l in ipairs(it.urls or {}) do
    if l.primary then return l.href end
  end
  return (it.urls or {})[1] and it.urls[1].href or nil
end

return {
  name = "onepassword", title = "1Password", app = ID, cli = "op", url = "https://developer.1password.com/docs/cli/get-started/",
  summary = "Items, passwords and codes through the op CLI",
  actions = {
    { "open", "Open 1Password", run = function() u.open(ID) end },
    { "get", "Get Field", needs = "cli:op", secret = true, returns = "field value",
      params = { { "item", "string", hint = "name or id" }, { "field", "string", default = "password" } },
      run = function(p) return op { "item", "get", p.item, "--fields", "label=" .. p.field, "--reveal" } end },
    { "otp", "One-Time Code", needs = "cli:op", secret = true, params = { { "item", "string" } }, returns = "current code",
      run = function(p) return op { "item", "get", p.item, "--otp" } end },
    { "read", "Read Reference", needs = "cli:op", secret = true, params = { { "ref", "string", "Reference", hint = "op://vault/item/field" } },
      returns = "secret value", run = function(p) return op { "read", p.ref } end },
  },
  sources = {
    { "items", "Items", needs = "cli:op", params = { { "vault", "string", opt = true } },
      returns = "{id, title, category, vault, urls}", ttl = 300,
      run = function(p)
        local args = { "item", "list", "--format", "json" }
        if p.vault then args[#args + 1] = "--vault=" .. p.vault end
        local ok, out = pcall(op, args)
        if not ok then
          error("1Password CLI can't read your vaults (" .. zwei._task.plain(out) .. "). In 1Password, turn on "
                .. "Settings › Developer › Integrate with 1Password CLI, then try again.", 0)
        end
        return zwei.json.decode(out) or {}
      end,
      item = function(it)
        local user, url = it.additional_information, website(it)
        local login = it.category == "LOGIN" or it.category == "PASSWORD"
      local function show() open_item(it) end
        local actions = {
        { "Open in 1Password", key = "cmd+shift+o", icon = "symbol:lock.open", run = show },
      }
      if login then
        actions[#actions + 1] = { "Paste Password", key = "cmd+enter", icon = "symbol:doc.on.clipboard",
                                  run = function() secret(field(it.id, "password"), "password", true) end }
      end
      if it.category == "LOGIN" then
        actions[#actions + 1] = { "Copy Username", key = "cmd+u", icon = "symbol:person", run = function()
            if user and user ~= "" then return secret(function() return user end, "username") end
            secret(field(it.id, "username"), "username")
        end }
        actions[#actions + 1] = { "Copy One-Time Code", key = "cmd+o", icon = "symbol:clock",
          run = function() secret(function() return op { "item", "get", it.id, "--otp" } end, "one-time code") end }
      end
        if url then
          actions[#actions + 1] = { "Open Website", key = "cmd+l", icon = "symbol:safari", run = function() zwei.open(url) end }
        end
        return {
          title = it.title, subtitle = join(login and user, (it.vault or {}).name),
          icon = ICONS[it.category] or "symbol:key", id = "1password." .. it.id,
          keywords = { url or "", login and user or "" }, action = login and "Copy Password" or "Open in 1Password",
          run = login and function() secret(field(it.id, "password"), "password") end or show,
          actions = actions,
        }
      end },
  },
}
