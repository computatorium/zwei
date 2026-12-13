---
icon: macwindow
summary: Snap windows, move them between displays, and save and restore named layouts.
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

## Save and restore a layout

Arrange the windows you want to keep, then run **Save Window Layout** and enter a name. **Window Layouts** lists your saved layouts. Press Return to restore one, or press → to review its windows. In the review, choose an open window for any ambiguous match, then select **Restore Layout**. Use the action menu to update, rename or delete a layout.

Zwei stores the position and size of each window relative to the usable area of its display. Restore uses windows that are already open. It looks for the original window or a unique exact title in the same app. The **Saved Layouts** settings let you match by app when there is only one saved window and one open window for that app, or use the primary display when a saved display is unavailable.

**Undo Window Move** reverses the most recent snap or restore. Zwei keeps up to ten moves during the current session. Set shortcuts for all three commands under **Layout Hotkeys**.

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
