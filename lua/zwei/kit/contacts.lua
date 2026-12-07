local u = require("zwei.kit").util

local ID <const> = "com.apple.AddressBook"

local SEARCH <const> = [[
var app = Application("com.apple.AddressBook");
var hits = app.people.whose({ name: { _contains: argv[0] } });
var names = hits.name(), ids = hits.id(), orgs = hits.organization();
var out = [];
for (var i = 0; i < names.length && i < 40; i++) {
  var p = hits[i];
  out.push({ name: names[i], id: ids[i], org: orgs[i] || "", emails: p.emails.value(), phones: p.phones.value() });
}
return out;]]

local ME <const> = [[
var p = Application("com.apple.AddressBook").myCard();
if (!p) return null;
return { name: p.name(), id: p.id(), org: p.organization() || "", emails: p.emails.value(), phones: p.phones.value() };]]

local function search(q) return u.jxa(SEARCH, q) or {} end

local function first(q, field)
  local hit = search(q)[1]
  if not hit then error("no contact matches " .. q, 0) end
  return hit[field][1]
end

local function show(id) u.open(ID, "addressbook://" .. id) end

return {
  name = "contacts", title = "Contacts", app = ID, summary = "Look up people, emails and numbers",
  actions = {
    { "show", "Show Contact", params = { { "id", "string", "Contact ID" } }, run = function(p) show(p.id) end },
    { "me", "My Card", returns = "{name, id, org, emails, phones}", run = function() return u.jxa(ME) end },
    { "email", "Email Address", params = { { "name", "string" } }, returns = "first email of the best match",
      run = function(p) return first(p.name, "emails") end },
    { "phone", "Phone Number", params = { { "name", "string" } }, returns = "first phone of the best match",
      run = function(p) return first(p.name, "phones") end },
  },
  sources = {
    { "search", "Search Contacts", params = { { "query", "string" } }, returns = "{name, id, org, emails, phones}",
      run = function(p) return search(p.query) end,
      item = function(c)
        local detail = c.emails[1] or c.phones[1] or c.org
        local acts = {}
        for _, e in ipairs(c.emails) do
          acts[#acts + 1] = { "Copy " .. e, icon = "symbol:envelope", run = function() zwei.clip.set(e) end }
        end
        for _, ph in ipairs(c.phones) do
          acts[#acts + 1] = { "Copy " .. ph, icon = "symbol:phone", run = function() zwei.clip.set(ph) end }
        end
        return { title = c.name, subtitle = detail, icon = "symbol:person.crop.circle", run = function() show(c.id) end,
                 actions = acts }
      end },
  },
}
