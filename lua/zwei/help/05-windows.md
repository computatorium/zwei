---
icon: macwindow
summary: Snap windows to halves, thirds and corners, and move them between displays.
---
# Windows

Zwei can move and resize the front window with a shortcut or from the launcher. Window commands need **Accessibility** access.

## Snap a window

Press a shortcut while the window is in front:

| Layout | Shortcut | Alias |
| --- | --- | --- |
| Left Half | ⌃⌥← | `lh` |
| Right Half | ⌃⌥→ | `rh` |
| Top Half | ⌃⌥↑ | `th` |
| Bottom Half | ⌃⌥↓ | `bh` |
| Maximize | ⌃⌥Return | `max` |
| Center | ⌃⌥C | `ctr` |
| Next Display | ⌃⌥⌘→ | `nd` |
| Previous Display | ⌃⌥⌘← | `pd` |

Or open the launcher, type the layout's name or alias, and press Return. Zwei hides the launcher and moves the window that was in front.

These layouts have no shortcut until you give them one: Top Left, Top Right, Bottom Left, Bottom Right, Left Third, Center Third, Right Third, Left Two Thirds and Right Two Thirds.

- **Center** keeps the window's size and moves it to the middle of the screen.
- **Next Display** and **Previous Display** keep the window's position relative to the screen, and shrink it if it doesn't fit.

## Change the shortcuts

Each layout has a setting named `windows.hotkey.<layout>`, with dashes written as underscores: `windows.hotkey.left`, `windows.hotkey.top_left`, `windows.hotkey.left_two_thirds`, `windows.hotkey.next_screen`. Change them in Settings under the Windows package, or in `init.lua`:

```lua
zwei.opt.windows.hotkey.top_left = "ctrl+alt+u"
zwei.opt.windows.hotkey.max = ""   -- no shortcut
```

## Other settings

| Setting | Default | What it does |
| --- | --- | --- |
| `windows.gap` | 0 | Space in points left around a snapped window, from 0 to 40 |
| `windows.layouts` | all | Which layouts appear as launcher commands. Shortcuts work either way |

## Switch windows

**Switch Windows** lists every open window. Choose one to bring it forward, press ⌘W to close it or ⌘M to minimize it. A browser window shows its tab count; press Tab or → to list its tabs and pick one. For ⌘Tab-style switching, see [Switcher](switcher.md).

## In Lua

```lua
local w = zwei.win.front()
if w then w:move("left-third") end

for _, w in ipairs(zwei.win.list()) do
  zwei.log(w.title)
end
```

`move` takes a layout name (`left`, `right`, `top`, `bottom`, `max`, `center`, `top-left`, `top-right`, `bottom-left`, `bottom-right`, `left-third`, `center-third`, `right-third`, `left-two-thirds`, `right-two-thirds`, `next-screen`, `prev-screen`) or four numbers `{ x, y, width, height }` in points. Windows also have `focus`, `close`, `minimize` and `fullscreen`. See [Lua API Reference](api.md).

In a workflow, the **Move Window** block does the same. See [Workflows](workflows.md).
