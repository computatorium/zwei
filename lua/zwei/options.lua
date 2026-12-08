local N <const> = _zwei_native

local core = {}

local at = {}

local function page(id, title, icon, order)
  core[id], at = true, { page = id }
  N.opt_page { id = id, title = title, icon = icon, group = "Zwei", order = order }
end

-- Packages keep their own page unless a core page has the same id.
local define_page = N.opt_page
N.opt_page = function(p)
  if p.group == "Zwei" or not core[p.id] then define_page(p) end
end

-- Where options land in Settings, by key or key prefix ending in "."; the longest match wins.
-- A rule is a table of fields or a function of the option returning one. `group` replaces
-- the option's own; page, tab, subgroup and order only fill what the option leaves unset.
local rules = {}
local function place(match, where) rules[match] = where end

local function placed(o)
  local best
  for m in pairs(rules) do
    if (o.key == m or (m:sub(-1) == "." and o.key:sub(1, #m) == m)) and (not best or #m > #best) then best = m end
  end
  if not best then return o end
  local w = rules[best]
  if type(w) == "function" then w = w(o) or {} end
  for _, f in ipairs { "page", "tab", "subgroup", "order" } do
    if o[f] == nil then o[f] = w[f] end
  end
  if w.group then o.group = w.group end
  return o
end

local define = N.opt_define
N.opt_define = function(o) return define(placed(o)) end

local function section(p, tab, group, subgroup) at = { page = p, tab = tab, group = group, subgroup = subgroup } end

local function opt(key, default, o)
  o = o or {}
  o.key, o.default = key, default
  for k, v in pairs(at) do
    if o[k] == nil then o[k] = v end
  end
  N.opt_define(o)
end

page("launcher", "General", "gearshape", 1)
section("launcher", nil, "Startup")
opt("launcher.login", true, { title = "Open at Login" })
section("launcher", nil, "Hotkeys")
opt("launcher.hotkey", "cmd+space", { type = "hotkey", title = "Show Zwei" })
section("launcher", nil, "Window")
opt("launcher.hide_on_blur", true, { title = "Hide When Unfocused" })
opt("launcher.reset_on_show", true, { title = "Start at Root" })
opt("launcher.hover_select", true, { title = "Select Results on Hover" })
section("launcher", nil, "Query")
opt("launcher.clear_on_hide", true, { title = "Clear Query on Hide" })
opt("launcher.remember_for", "10m", { type = "duration", title = "Keep Query For" })
opt("launcher.select_on_show", false, { title = "Select Query When Shown" })
section("launcher", nil, "Results")
opt("launcher.max_results", 50, { min = 5, max = 200, title = "Maximum Results" })
opt("launcher.suggestions", 6, { min = 0, max = 20, title = "Suggestions" })
opt("launcher.empty", "suggestions", { choices = { "suggestions", "all" }, title = "Empty Search Shows" })
section("launcher", nil, "Notifications")
opt("notify.enabled", true, { title = "Show Notifications" })
opt("notify.sound", "", { type = "sound", title = "Sound" })

page("search", "Search", "magnifyingglass", 2)
section("search", "Ranking", "Matching")
opt("search.match", "fuzzy", { choices = { "fuzzy", "substring" }, title = "Matching" })
opt("search.case", "ignore", { choices = { "ignore", "smart", "respect" }, title = "Letter Case" })
opt("search.strictness", 0, { type = "number", min = 0, max = 0.9, step = 0.05, title = "Strictness" })
section("search", "Ranking", "Boosts")
opt("search.rank.frecency", 1, { type = "number", min = 0, max = 3, step = 0.1, unit = "×", title = "Frequent and Recent" })
opt("search.rank.prefix", 10, { type = "number", min = 0, max = 100, step = 5, title = "Prefix Match" })
opt("search.rank.exact", 45, { type = "number", min = 0, max = 200, step = 5, title = "Exact Match" })
opt("search.rank.alias", 400, { type = "number", min = 0, max = 1000, step = 10, title = "Alias Match" })
opt("search.rank.keywords", 0.7, { type = "number", min = 0, max = 1, step = 0.05, unit = "×", title = "Keyword Match" })
section("search", "Ranking", "Learning")
opt("search.learn", true, { title = "Learn From Choices" })
section("search", "Sources", "Sources")
opt("search.disabled", {}, { type = "list", provider = "sources", title = "Disabled Sources" })
opt("search.hidden", {}, { type = "list", provider = "sources", title = "Hidden From Main Search" })
opt("search.order", {}, { type = "list", title = "Source Order" })
opt("search.weights", {}, { type = "map", title = "Source Weights" })
opt("search.reserve", { ["files.root"] = 1 }, { type = "map", title = "Reserved Results" })
opt("search.min_query", {}, { type = "map", title = "Minimum Query Lengths" })
section("search", "Aliases & Keywords", "Aliases")
opt("launcher.aliases", {
  fs = "Search Files", find = "Search Files", cb = "Clipboard History", clip = "Clipboard History",
  snip = "Snippets", tdm = "Toggle Dark Mode", dark = "Toggle Dark Mode", wifi = "Toggle Wi-Fi",
  bt = "Toggle Bluetooth", hf = "Toggle Hidden Files", mute = "Toggle Mute", volup = "Volume Up",
  voldown = "Volume Down", pp = "Play / Pause", next = "Next Track", prev = "Previous Track",
  np = "Now Playing", out = "Sound Output", lock = "Lock Screen", ls = "Lock Screen",
  sleep = "Sleep", sd = "Sleep Displays", sleepdisplays = "Sleep Displays", restart = "Restart",
  shutdown = "Shut Down", logout = "Log Out", lo = "Log Out", screensaver = "Screen Saver",
  ss = "Screen Saver", et = "Empty Trash", emptytrash = "Empty Trash", ejectall = "Eject All Disks",
  ej = "Eject All Disks", qa = "Quit All Apps", quitall = "Quit All Apps", fq = "Force Quit",
  forcequit = "Force Quit", mi = "Search Menu Items", menu = "Search Menu Items", web = "Search the Web",
  lt = "Large Type", uuid = "Generate UUID", pw = "Generate Password", pass = "Generate Password",
  def = "Define Word", define = "Define Word", si = "System Information",
  lh = "Left Half", rh = "Right Half", th = "Top Half", bh = "Bottom Half", max = "Maximize",
  ctr = "Center", nd = "Next Display", pd = "Previous Display",
  cal = "Calendar", sp = "System Settings", am = "Activity Monitor", term = "Terminal",
  wf = "Workflows", nwf = "New Workflow", pomo = "Pomodoro", focus = "Start Focus", brk = "Start Break",
  caf = "Caffeinate", decaf = "Decaffeinate", ttt = "Tic-Tac-Toe", c4 = "Connect Four",
  zs = "Settings", prefs = "Settings", rl = "Reload Config", ec = "Edit Config", pkg = "Packages",
  log = "Open Log", up = "Check for Updates",
}, { type = "map", title = "Aliases" })
section("search", "Aliases & Keywords", "Keywords")
opt("launcher.keywords", {
  fs = "'", f = "'", find = "'", open = "'", file = "'",
  sh = ">", cmd = ">", lua = "=",
  go = "g", google = "g", duck = "ddg", wiki = "w", wp = "w", youtube = "yt", github = "gh",
  map = "maps", translate = "tr", amazon = "amz", reddit = "r", twitter = "x", wolfram = "wa",
  perplexity = "pplx", chatgpt = "gpt", claude = "cl", imdb = "imdb", ebay = "ebay", mdn = "mdn",
  hn = "hn", pypi = "pypi", brew = "brew", docs = "docs", apple = "dev", linkedin = "li", gmail = "gmail",
}, { type = "map", title = "Keywords" })
section("search", "Fallbacks", "Fallbacks")
opt("search.max_fallbacks", 4, { min = 0, max = 10, title = "Maximum Fallbacks" })

page("appearance", "Appearance", "paintbrush", 3)
section("appearance", "Theme", "Theme")
opt("appearance.theme", "glass", { choices = {} })
opt("appearance.scheme", "auto", { choices = { "auto", "light", "dark" }, title = "Color Scheme" })
opt("appearance.material", "glass", { choices = { "glass", "clear", "blur", "solid" } })
opt("appearance.opacity", 0, { type = "number", min = 0, max = 1, step = 0.05, title = "Background Opacity" })
section("appearance", "Theme", "Colors")
opt("appearance.accent", "", { type = "color", title = "Accent Color" })
opt("appearance.tint", "", { type = "color", title = "Tint Color" })
opt("appearance.background", "", { type = "color", title = "Background Color" })
opt("appearance.selection", "subtle", { choices = { "subtle", "accent", "outline" }, title = "Selection Style" })
opt("appearance.selection_color", "", { type = "color", title = "Selection Color" })
opt("appearance.selection_text", "", { type = "color", title = "Selected Text Color" })
opt("appearance.text", "", { type = "color", title = "Text Color" })
opt("appearance.text_secondary", "", { type = "color", title = "Secondary Text Color" })
opt("appearance.separator", "", { type = "color", title = "Separator Color" })
section("appearance", "Window", "Size")
opt("appearance.layout", "list", { choices = { "list", "bar" } })
opt("appearance.width", 640, { min = 420, max = 1400, step = 10, unit = "pt" })
opt("appearance.max_rows", 8, { min = 3, max = 30, title = "Maximum Rows" })
opt("appearance.corner_radius", 26, { min = 0, max = 40, unit = "pt", title = "Outer Corner Radius" })
opt("appearance.padding", 16, { min = 6, max = 48, unit = "pt" })
opt("appearance.shadow", true, { title = "Shadow" })
section("appearance", "Window", "Position")
opt("appearance.position", "top", { choices = { "top", "center", "mouse" } })
opt("appearance.top", 0.22, { type = "number", min = 0, max = 0.8, step = 0.01, title = "Distance from Top" })
opt("appearance.screen", "mouse", { choices = { "mouse", "active", "primary", "second", "third" }, title = "Display" })
section("appearance", "Results", "Rows")
opt("appearance.density", "compact", { choices = { "comfortable", "compact", "dense" } })
opt("appearance.selection_radius", 12, { min = 0, max = 36, unit = "pt", title = "Selection Corner Radius" })
opt("appearance.icons", true, { title = "Show Icons" })
opt("appearance.icon_style", "plain", { choices = { "plain", "tile" }, title = "Custom Command Symbols" })
opt("appearance.subtitles", true, { title = "Show Subtitles" })
opt("appearance.badges", true, { title = "Show Badges" })
opt("appearance.sections", true, { title = "Section Headers" })
opt("appearance.scrollbar", "overlay", { choices = { "overlay", "always", "hidden" }, title = "Scroll Bar" })
for _, d in ipairs { { "comfortable", 46, 34 }, { "compact", 38, 28 }, { "dense", 30, 22 } } do
  local name = d[1]:gsub("^%l", string.upper)
  section("appearance", "Results", "Density", name)
  opt("appearance.row_height." .. d[1], d[2], { min = 20, max = 90, unit = "pt", title = "Row Height" })
  opt("appearance.icon_size." .. d[1], d[3], { min = 12, max = 64, unit = "pt", title = "Icon Size" })
end
section("appearance", "Results", "Footer")
opt("appearance.footer", true, { title = "Show Footer" })
opt("appearance.footer_hints", true, { title = "Shortcut Hints" })
section("appearance", "Results", "Preview")
opt("launcher.preview", "auto", { choices = { "auto", "always", "never" }, title = "Preview" })
opt("appearance.preview_position", "right", { choices = { "right", "left" }, title = "Preview Side" })
opt("appearance.preview_width", 56, { min = 30, max = 75, unit = "%", title = "Preview Width" })
section("appearance", "Text", "Font")
opt("appearance.font", "", { type = "font" })
opt("appearance.mono", false, { title = "Monospaced" })
opt("appearance.highlight_matches", true)
section("appearance", "Text", "Size")
opt("appearance.query_font_size", 21, { type = "number", min = 12, max = 40, step = 1, unit = "pt", title = "Search Field" })
opt("appearance.font_size", 15, { type = "number", min = 10, max = 24, step = 1, unit = "pt", title = "Titles" })
opt("appearance.subtitle_font_size", 13, { type = "number", min = 8, max = 22, step = 1, unit = "pt", title = "Subtitles" })
opt("appearance.section_font_size", 11, { type = "number", min = 8, max = 18, step = 1, unit = "pt", title = "Section Headers" })
section("appearance", "Text", "Search Field")
opt("launcher.placeholder", "Search", { title = "Placeholder Text" })
opt("appearance.search_icon", "zwei", { choices = { "zwei", "magnifying_glass", "none", "custom" }, title = "Search Box Icon" })
opt("appearance.search_icon_custom", "magnifyingglass", { title = "Custom Search Box Icon" })
section("appearance", "Motion", "Motion")
opt("appearance.motion", 1, { type = "number", min = 0, max = 2, step = 0.1, unit = "×", title = "Animation Duration" })
opt("appearance.motion_style", "fluid", { choices = { "fluid", "snappy", "subtle" }, title = "Animation Style" })
opt("appearance.animate_results", true, { title = "Animate Results" })
opt("appearance.glide", true, { title = "Gliding Selection" })
place("motion.", { page = "appearance", tab = "Motion", group = "Motion" })
section("appearance", "Overlays", "Toasts")
opt("toast.duration", "2s", { type = "duration", min = 1, max = 30, title = "Duration" })
opt("toast.position", "bottom", { choices = { "bottom", "center", "top" } })
opt("toast.font_size", 14, { min = 10, max = 28, unit = "pt", title = "Text Size" })
section("appearance", "Overlays", "Large Type")
opt("largetype.font", "", { type = "font" })
opt("largetype.size", 160, { min = 32, max = 320, step = 8, unit = "pt", title = "Maximum Size" })
opt("largetype.duration", "0s", { type = "duration", title = "Dismiss After" })

page("keys", "Keys", "keyboard", 4)
section("keys", nil, "Navigation")
opt("keys.next", "ctrl+n", { type = "hotkey", title = "Next Result" })
opt("keys.previous", "ctrl+p", { type = "hotkey", title = "Previous Result" })
opt("keys.vim", true, { title = "Control-J and Control-K Move" })
opt("keys.numbers", true, { title = "Command-Number Opens Result" })
section("keys", nil, "Launcher")
opt("keys.actions", "cmd+k", { type = "hotkey", title = "Show Actions" })
opt("keys.home", "cmd+escape", { type = "hotkey", title = "Back to Root" })
opt("keys.settings", "cmd+,", { type = "hotkey", title = "Open Settings" })
opt("keys.close", "cmd+w", { type = "hotkey", title = "Close" })
section("keys", nil, "Actions")
opt("keys.open", "enter", { type = "hotkey", title = "Open" })
opt("keys.reveal", "cmd+enter", { type = "hotkey", title = "Show in Finder" })
opt("keys.quicklook", "cmd+y", { type = "hotkey", title = "Quick Look" })
opt("keys.copy", "cmd+c", { type = "hotkey", title = "Copy" })
opt("keys.copy_path", "cmd+shift+c", { type = "hotkey", title = "Copy Path" })
opt("keys.trash", "cmd+delete", { type = "hotkey", title = "Move to Trash" })

page("switcher", "Switcher", "square.grid.3x2", 5)
place("windows.switcher.", function(o)
  local g = (o.group or ""):gsub("^Switcher%s*", "")
  if g == "" then g = "General" end
  return { page = "switcher", tab = g, group = g }
end)
place("windows.hotkey.switcher", { page = "switcher", tab = "General", group = "General" })

page("menubar", "Menu Bar", "menubar.rectangle", 6)
section("menubar", "General", "Zwei")
opt("launcher.menu", true, { title = "Show Zwei Icon" })
place("bar.", { page = "menubar", tab = "General" })
place("pomodoro.menu.", { page = "menubar", tab = "Pomodoro", group = "Pomodoro" })
place("caffeine.menu.", { page = "menubar", tab = "Caffeine", group = "Caffeine" })
for id, tab in pairs { battery = "Battery", clipmenu = "Clipboard", countdown = "Timer", focus = "Focus",
                       flowmenu = "Workflows", monitor = "System Monitor", nowplaying = "Now Playing",
                       worldclock = "World Clock" } do
  place(id .. ".", function(o)
    return { page = "menubar", tab = tab, group = (o.group or "") ~= "" and o.group or tab }
  end)
end

page("files", "Files", "doc", 7)
place("files.root", { tab = "Search", group = "Results" })
place("files.limit", { tab = "Search", group = "Results" })
place("files.", { tab = "Index" })
place("files.preview.", { tab = "Previews", group = "Previews" })
place("files.terminal", { tab = "Actions", group = "Apps" })
place("files.hotkey.", { tab = "Search", group = "Hotkeys" })

page("clipboard", "Clipboard", "doc.on.clipboard", 8)

page("workflows", "Workflows", "point.3.connected.trianglepath.dotted", 9)
place("flows.", { page = "workflows" })

page("packages", "Packages", "shippingbox", 10)
opt("packages.disabled", {}, { type = "list", provider = "packages", title = "Disabled Packages" })

page("updates", "Updates", "arrow.down.circle", 11)

page("advanced", "Advanced", "wrench.and.screwdriver", 12)
section("advanced", nil, "Developer")
opt("launcher.editor", "", { type = "app", title = "Text Editor" })
opt("advanced.problems", true, { title = "Show Problems in Footer" })
section("advanced", nil, "Logs")
opt("advanced.log_level", "debug", { choices = { "debug", "info", "warn", "error" }, title = "Log Level" })

place("apps.", { page = "search", tab = "Sources", group = "Applications" })
place("web.fallbacks", { page = "search", tab = "Fallbacks", group = "Fallbacks" })
place("web.browser", { page = "search", tab = "Fallbacks", group = "Browser" })
place("web.engines", { page = "search", tab = "Aliases & Keywords", group = "Search Engines" })
place("web.links", { page = "search", tab = "Aliases & Keywords", group = "Quicklinks" })

local function by(tabs, default)
  return function(o) return { tab = tabs[o.group or ""] or default } end
end
place("pomodoro.", by({ Durations = "Timer", Flow = "Timer", Alerts = "Alerts", Integrations = "Integrations" }, "Timer"))
place("caffeine.", by({ Protection = "Protection", Lid = "Protection" }, "Session"))
place("games.", function(o) return { tab = o.group ~= "General" and o.group or "General" } end)
place("windows.hotkey.", { group = "Hotkeys" })
place("agents.", { group = "Launching" })
place("agents.bar", { group = "Activity" })
place("agents.refresh", { group = "Activity" })
place("agents.ax_flags", { group = "Agent Tricks" })
place("agents.ax_install", { group = "Agent Tricks" })
place("develop.", { group = "Projects" })

local function theme(name, t)
  local o = {}
  for k, v in pairs(t) do o[(k == "title" or k:find(".", 1, true)) and k or "appearance." .. k] = v end
  N.theme(name, o)
end

-- Glass and other materials over the desktop.
theme("glass", { title = "Liquid Glass", opacity = 0.15 })
theme("clear", { title = "Clear Glass", material = "clear", scheme = "dark", background = "#0c0c0e", opacity = 0.62 })
theme("tinted", { title = "Tinted Glass", tint = "#2f5f9e40", accent = "#3a72c4", opacity = 0.2 })
theme("frost", { material = "blur", opacity = 0.12 })
theme("aqua", {
  material = "blur", scheme = "light", text = "#1d1d1f", text_secondary = "#48484d", accent = "#0a58bf",
  selection = "accent", selection_text = "#ffffff",
})
theme("spotlight", { opacity = 0.15, query_font_size = 26, corner_radius = 30, padding = 22, footer = false })
theme("mono", { opacity = 0.15, mono = true, selection = "outline", density = "compact" })
theme("aurora", {
  material = "clear", scheme = "dark", background = "#170c36", opacity = 0.5, tint = "#7c4dff40", text = "#f4efff",
  text_secondary = "#c3b6e6", separator = "#f4efff24", accent = "#c49bff", selection = "accent", selection_color = "#7c4ddb",
  selection_text = "#ffffff", density = "comfortable", corner_radius = 34, selection_radius = 17, padding = 20,
})
theme("popover", {
  position = "mouse", width = 460, max_rows = 7, opacity = 0.2, corner_radius = 18, selection_radius = 8, padding = 12,
  query_font_size = 17, font_size = 14, subtitle_font_size = 12, selection = "accent", sections = false, footer = false,
  ["launcher.preview"] = "never",
})
theme("hud", {
  title = "HUD",
  material = "blur", scheme = "dark", width = 540, max_rows = 10, density = "dense", query_font_size = 17, font_size = 13,
  subtitle_font_size = 11, corner_radius = 14, selection_radius = 6, padding = 12, accent = "#0a84ff", selection = "accent",
  selection_color = "#0064d2", selection_text = "#ffffff", subtitles = false, sections = false, footer = false,
})
theme("zen", {
  material = "clear", opacity = 0.35, position = "center", width = 560, max_rows = 6, density = "comfortable",
  query_font_size = 30, font_size = 17, padding = 28, corner_radius = 36, selection_radius = 14, search_icon = "none",
  icons = false, subtitles = false, sections = false, badges = false, footer = false, ["launcher.preview"] = "never",
})

-- Solid surfaces.
theme("graphite", {
  material = "solid", scheme = "dark", background = "#1c1c1e", text = "#e5e5e7", text_secondary = "#98989d",
  separator = "#38383a", accent = "#6e6e73", selection = "accent", selection_text = "#ffffff",
})
theme("paper", {
  material = "solid", scheme = "light", background = "#fbfaf7", text = "#1d1d1f", text_secondary = "#5e5e63",
  separator = "#d9d6cf",
})
theme("ink", {
  material = "solid", scheme = "dark", background = "#141414", text = "#e4e4e4", text_secondary = "#9b9b9b",
  separator = "#333333",
})
theme("newsprint", {
  material = "solid", scheme = "light", background = "#f3efe6", text = "#1b1a17", text_secondary = "#5d584e",
  separator = "#1b1a1733", accent = "#b3261e", selection = "accent", selection_color = "#1b1a17", selection_text = "#f3efe6",
  font = "Georgia", query_font_size = 27, font_size = 16, subtitle_font_size = 13, density = "comfortable",
  corner_radius = 4, selection_radius = 0, padding = 22, icons = false,
})
theme("phosphor", {
  material = "solid", scheme = "dark", background = "#050a06", text = "#4dff88", text_secondary = "#2fbf62",
  separator = "#4dff8833", accent = "#4dff88", selection = "outline", mono = true, density = "dense", font_size = 14,
  query_font_size = 18, corner_radius = 6, selection_radius = 2, search_icon = "none", icons = false, sections = false,
})
theme("high_contrast", {
  material = "solid", scheme = "dark", background = "#000000", text = "#ffffff", text_secondary = "#d6d6d6",
  separator = "#ffffff80", accent = "#ffd60a", selection = "accent", selection_text = "#000000", density = "comfortable",
  font_size = 17, query_font_size = 24, subtitle_font_size = 14, corner_radius = 12, selection_radius = 8,
})

-- Editor palettes, light before dark.
theme("catppuccin_latte", {
  material = "solid", scheme = "light", background = "#eff1f5", text = "#4c4f69", text_secondary = "#5c5f77",
  separator = "#4c4f6938", accent = "#8839ef",
})
theme("catppuccin_frappe", {
  title = "Catppuccin Frappé", material = "solid", scheme = "dark", background = "#303446", text = "#c6d0f5",
  text_secondary = "#b5bfe2", separator = "#c6d0f51f", accent = "#ca9ee6",
})
theme("catppuccin_macchiato", {
  material = "solid", scheme = "dark", background = "#24273a", text = "#cad3f5", text_secondary = "#a5adcb",
  separator = "#cad3f51f", accent = "#c6a0f6",
})
theme("catppuccin_mocha", {
  material = "solid", scheme = "dark", background = "#1e1e2e", text = "#cdd6f4", text_secondary = "#a6adc8",
  separator = "#cdd6f41f", accent = "#cba6f7",
})
theme("nord", {
  material = "solid", scheme = "dark", background = "#2e3440", text = "#d8dee9", text_secondary = "#b4bccb",
  separator = "#d8dee91f", accent = "#88c0d0",
})
theme("dracula", {
  material = "solid", scheme = "dark", background = "#282a36", text = "#f8f8f2", text_secondary = "#a0a8cc",
  separator = "#44475a", accent = "#bd93f9",
})
theme("solarized_light", {
  material = "solid", scheme = "light", background = "#fdf6e3", text = "#073642", text_secondary = "#4f646b",
  separator = "#ddd6c1", accent = "#268bd2",
})
theme("solarized_dark", {
  material = "solid", scheme = "dark", background = "#002b36", text = "#93a1a1", text_secondary = "#839496",
  separator = "#0d4150", accent = "#268bd2",
})
theme("gruvbox_light", {
  material = "solid", scheme = "light", background = "#fbf1c7", text = "#3c3836", text_secondary = "#665c54",
  separator = "#d5c4a1", accent = "#076678",
})
theme("gruvbox_dark", {
  material = "solid", scheme = "dark", background = "#282828", text = "#ebdbb2", text_secondary = "#bdae93",
  separator = "#504945", accent = "#d79921",
})
theme("tokyo_day", {
  material = "solid", scheme = "light", background = "#e1e2e7", text = "#2e4f9e", text_secondary = "#56609a",
  separator = "#2e4f9e38", accent = "#2e7de9",
})
theme("tokyo_night", {
  material = "solid", scheme = "dark", background = "#1a1b26", text = "#c0caf5", text_secondary = "#9aa5ce",
  separator = "#c0caf51f", accent = "#7aa2f7",
})
theme("rose_pine_dawn", {
  title = "Rosé Pine Dawn", material = "solid", scheme = "light", background = "#faf4ed", text = "#464261",
  text_secondary = "#5f5b78", separator = "#d6cfcd", accent = "#907aa9",
})
theme("rose_pine", {
  title = "Rosé Pine", material = "solid", scheme = "dark", background = "#191724", text = "#e0def4",
  text_secondary = "#a7a3c2", separator = "#403d52", accent = "#c4a7e7",
})
theme("one_light", {
  material = "solid", scheme = "light", background = "#fafafa", text = "#383a42", text_secondary = "#696c77",
  separator = "#d4d4d6", accent = "#4078f2",
})
theme("one_dark", {
  material = "solid", scheme = "dark", background = "#282c34", text = "#c8ccd4", text_secondary = "#8f96a4",
  separator = "#3e4451", accent = "#61afef",
})
theme("github_light", {
  title = "GitHub Light", material = "solid", scheme = "light", background = "#ffffff", text = "#1f2328",
  text_secondary = "#59636e", separator = "#d1d9e0", accent = "#0969da",
})
theme("github_dark", {
  title = "GitHub Dark", material = "solid", scheme = "dark", background = "#0d1117", text = "#c9d1d9",
  text_secondary = "#8b949e", separator = "#30363d", accent = "#2f81f7",
})
theme("everforest_light", {
  material = "solid", scheme = "light", background = "#fdf6e3", text = "#525f66", text_secondary = "#66756b",
  separator = "#525f663a", accent = "#2f8f6a",
})
theme("everforest", {
  material = "solid", scheme = "dark", background = "#2d353b", text = "#d3c6aa", text_secondary = "#9da9a0",
  separator = "#3d484d", accent = "#a7c080",
})
theme("kanagawa_lotus", {
  material = "solid", scheme = "light", background = "#f2ecbc", text = "#545464", text_secondary = "#6d6a5e",
  separator = "#5454643a", accent = "#4d699b", selection = "outline",
})
theme("kanagawa", {
  material = "solid", scheme = "dark", background = "#1f1f28", text = "#dcd7ba", text_secondary = "#938aa9",
  separator = "#363646", accent = "#7e9cd8", selection = "outline",
})

-- Classic launchers.
theme("rofi", {
  title = "rofi",
  material = "solid", scheme = "light", background = "#fdf6e3", text = "#002b36", text_secondary = "#586875",
  separator = "#002b36", accent = "#268bd2", selection = "accent", selection_color = "#586875", selection_text = "#eee8d5",
  mono = true, position = "center", width = 600, max_rows = 12, density = "dense", padding = 10, font_size = 13,
  query_font_size = 14, subtitle_font_size = 12, corner_radius = 0, selection_radius = 0, shadow = false,
  icons = false, subtitles = false, sections = false, footer = false, search_icon = "none",
  ["appearance.row_height.dense"] = 24, ["launcher.preview"] = "never",
})
theme("dmenu", {
  title = "dmenu",
  layout = "bar", position = "top", top = 0, material = "solid", scheme = "dark", background = "#222222",
  text = "#bbbbbb", text_secondary = "#8f8f8f", separator = "#444444", accent = "#5fafd7", selection = "accent",
  selection_color = "#005577", selection_text = "#eeeeee", mono = true, density = "dense", font_size = 14,
  query_font_size = 14, padding = 8, corner_radius = 0, selection_radius = 0, shadow = false, icons = false,
  subtitles = false, search_icon = "none",
})
