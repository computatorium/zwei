---
icon: gearshape
summary: How Settings, init.lua and the settings block fit together, and which value wins.
---
# Settings and init.lua

Zwei keeps all its configuration in one Lua file, `~/.config/zwei/init.lua`. The Settings window and the `zwei config` command write preferences to a fenced block inside that file. When a literal assignment such as `zwei.opt.appearance.theme = "glass"` sets an option, Settings edits that value in place. A computed value links back to its source line.

## Open Settings

Press ⌘, in the launcher, run **Settings** (alias `zs`), or choose **Settings…** from the Zwei menu bar icon.

Run **Hotkeys**, **Aliases** or **Favorites** to jump directly to that setting.

- Expand a page in the sidebar to browse groups and individual settings. Package controls live under **Packages**.
- Search by name, key, page, group or choice. Try `shortcut selection`, `screen recording` or `liquid glass`. Click **Show** to jump to a group, or right-click a result and choose **Show in Settings**.
- Right-click a setting to **Copy as Lua** or **Copy Key**. **Reset to Inherited Value** removes an editable override. A source link shows where to edit protected values.
- Open **Search › Personal** to reorder **Favorites**, edit **Saved Searches** or give a command, app or saved search a hotkey. Escape cancels recording. Delete clears a shortcut.
- Choose **Files…** under **Favorites** to add files or folders together. In the aliases table, type part of a name in **Target** to choose a command, app or saved search by its ID.
- To find invoices again, click **Add** under **Saved Searches**, name the search **Invoices** and enter `'invoice` as the query. Renaming a search updates its favorite, aliases and hotkey together. Saved queries appear in plain text in `init.lua`.
- Under **Appearance**, **Use Theme Settings** clears the editable settings block overrides for the current theme in one save. The tooltip lists the affected keys.

Most settings apply as you edit. Finish a text field with Return. For structured JSON, click **Apply**. In the built-in Lua editor, use **Save and Reload**. Switching to the form or searching also saves your Lua edits first.

## Where your configuration lives

| What | Where |
| --- | --- |
| Configuration | `~/.config/zwei/init.lua` (or `$ZWEI_CONFIG_DIR`, or `$XDG_CONFIG_HOME/zwei`) |
| Workflows | `~/.config/zwei/flows/` |
| Data: packages, stored data, the log | `~/.local/share/zwei/` (or `$ZWEI_DATA_DIR`, or `$XDG_DATA_HOME/zwei`) |
| Installed packages | `~/.local/share/zwei/plugins/` |
| Log | `~/.local/share/zwei/zwei.log` |

`zwei config path` prints the real locations. **Edit Config** (alias `ec`) or **Edit init.lua** in the menu bar opens the file in your editor (`launcher.editor` in Settings › Advanced).

**Advanced** includes **Open Config Folder** and **Reveal Backup**. The backup is a copy of your previous configuration file. It can include private information. To recover edits, compare that copy with `init.lua`, restore the lines you need, then reload. Workflows, installed packages and their data live separately.

## The settings block

When you change a setting, Zwei writes it between two marker lines in `init.lua`:

```lua
-- zwei:settings begin (edited by Settings and `zwei config`)
zwei.settings {
  appearance = { theme = "nord", width = 760 },
  launcher = { hotkey = "cmd+space" },
}
-- zwei:settings end
```

- A dotted key means the same as the nested form, at any depth: `["launcher.hotkey"] = ""` is `launcher = { hotkey = "" }`. If a key is set both ways, the dotted one wins and Problems says it is set twice.
- `""` and `false` are real values that override the default. `["launcher.hotkey"] = ""` means no global shortcut.
- A key that no setting claims shows in Problems and `zwei doctor`, with a suggestion when one is close.
- When Settings changes a value, it edits it where it is, in the form you wrote it, and keeps your comments.
- Zwei rewrites only the text between the markers. Leave the markers in place; without the end marker, Zwei refuses to save settings.
- Values are sorted, and durations are written as text such as `"25m"`.
- Setting an option to its inherited value removes the override. Unfenced `zwei.settings` declarations supply defaults ahead of the theme.
- If a table contains expressions or comments, edit it in Lua to keep them intact. Write a map as `search = { reserve = { ["files.root"] = 2 } }` to edit it in Settings. A dotted field like `["search.reserve.files.root"] = 2` needs a manual edit.
- The first time Zwei changes the file in a session, it saves the previous version as `init.lua.bak`.
- If the block has a Lua error, Zwei won't change settings until you fix it.

Don't edit the block by hand while Zwei is running. Use Settings or `zwei config` instead.

## Code over settings

A value can come from four places. The first one that has it wins:

1. **Code**: a value your Lua sets for the session, such as `zwei.opt.appearance.width = 800` in `init.lua`.
2. **Settings**: the settings block.
3. **Theme**: the current theme.
4. **Default**.

Settings and `zwei config set` edit simple, single-line `zwei.opt` literal assignments in your init.lua directly, preserving trailing comments. Reset removes the assignment and reloads the inherited value. For expressions and settings supplied by other Lua files, Settings shows the source so you can edit the code. An unfenced `zwei.settings { … }` supplies defaults for the managed block.

This lets you keep personal logic in code, for example a different width on a laptop, while leaving everything else to Settings:

```lua
if #zwei.screen.list() == 1 then
  zwei.opt.appearance.width = 640
end
```

## Settings from Terminal

```sh
zwei config list                   # every setting with its value and where it comes from
zwei config list appearance        # only keys that start with appearance
zwei config get launcher.hotkey
zwei config set appearance.width 800
zwei config set web.fallbacks '["g", "w"]'
zwei config toggle files.hidden
zwei config unset appearance.width  # remove an override
zwei config lua                    # print the settings block
zwei config edit                   # open init.lua in $EDITOR, then reload
zwei config schema                 # every setting as JSON
```

Values are read as JSON when they parse, otherwise as text. These commands work whether or not the app is running.

## Settings in Lua

| Code | What it does |
| --- | --- |
| `zwei.opt.appearance.width` | Read a value |
| `zwei.opt.appearance.width = 800` | Set it for this session (origin `code`), without saving |
| `zwei.option.set("appearance.width", 800)` | Set it and save it to the settings block |
| `zwei.option.reset("appearance.width")` | Back to the default |
| `zwei.option.origin("appearance.width")` | `"code"`, `"settings"`, `"theme"` or `"default"` |
| `zwei.option.watch("appearance", fn)` | Call `fn(value, key)` when a key under `appearance` changes |
| `zwei.settings.open("appearance")` | Open Settings at a page |

Read options each time you use them, rather than once at startup, so changes apply right away.

## What runs at startup

1. Zwei's own settings are defined.
2. The settings block runs.
3. The builtin packages load, then your installed packages.
4. The rest of `init.lua` runs. It can `require` other files in the config folder.
5. Each package's `setup` runs.

## Reload

Zwei doesn't watch `init.lua`. After you edit it, run **Reload Config** (alias `rl`), choose **Reload** from the menu bar icon (⌘R in its menu), or run `zwei reload`, which prints any errors. A reload clears session values and starts over.

To reload every time you save a Lua file in the config folder, add this to `init.lua`:

```lua
zwei.dev.watch(true)
```
