---
icon: square.grid.3x2
summary: Replace Command-Tab with a searchable app and window switcher.
---
# Switcher

The switcher replaces ⌘Tab. It shows your apps or windows, lets you search them, and can quit, hide, close or minimize without leaving the keyboard.

The switcher needs **Accessibility** access. If Zwei doesn't have it, choose **Allow Accessibility…** from the Zwei menu bar icon. See [Troubleshooting](troubleshooting.md#grant-permissions).

## Switch apps

1. Hold ⌘ and press Tab. After a short delay (`windows.switcher.delay`, 0.12 seconds), the switcher appears.
2. Press Tab again to move on, or ⇧Tab to move back. Holding ⇧ when you start goes backwards from the end.
3. Let go of ⌘ to switch to the selected item.

A quick ⌘Tab that you release before the delay switches straight to the previous app without showing anything.

Choosing a hidden app shows it. Choosing an app whose windows are all minimized restores one.

## Keys while the switcher is open

| Key | What it does |
| --- | --- |
| Tab, ⇧Tab | Next, previous |
| Arrow keys | Move; ↑ and ↓ move by row or open the selected app’s windows with ↓ in a single-row grid |
| Page Up, Page Down | Move by five |
| 1 to 9 | Switch to that item |
| A letter | Jump to the next item whose name starts with it |
| Return | Switch |
| / | Search |
| \` (backtick) | Show the selected app's windows, or cycle through them |
| \\ | Show the browser's tabs |
| Q | Quit the app (⌥Q force quits) |
| H | Hide or show the app |
| W | Close the window |
| M | Minimize or restore the window |
| F | Toggle full screen |
| N | Switch to the app and make a new window (⌘N) |
| Escape | Clear the search, leave a window or tab list, or close |

You can also click an item, hover to select, and scroll to step through items. When the switcher stays open, clicking outside closes it.

## Search in the switcher

Press **/** while the switcher is open, then type. Zwei matches app names and, with the **Clear** preview style, window titles. With **Launch Apps from Search** on (`windows.switcher.launch`), apps that aren't running appear too, so you can start them from the switcher.

`windows.switcher.search` decides how search starts:

- `key`: press the search key first (`windows.switcher.search_key`, `/` by default).
- `type`: typing filters right away. Hold ⇧ with a letter for the action keys above.
- `off`: no search.

While you search, the switcher stays open after you let go of ⌘.

## Switch browser tabs

Select Safari, Chrome, Brave, Edge, Vivaldi, Chromium, Opera or Arc and press **\\** to list its tabs. The first time, macOS asks whether Zwei may control the browser. Turn on **Browser Tabs as Rows** (`windows.switcher.tabs`) to list tabs as rows in grouped mode.

## Choose what's shown

| Setting | Values | Default |
| --- | --- | --- |
| `windows.switcher.mode` | `apps` (one entry per app), `windows` (one per window), `grouped` (each app followed by its windows) | `apps` |
| `windows.switcher.layout` | `grid`, `list`, `previews` | `grid` |
| `windows.switcher.preview_style` | `clear`, `blurred`, `glass` | `clear` |
| `windows.switcher.scope` | `all` Spaces, the current `space`, or this `screen` | `all` |
| `windows.switcher.display` | `all`, the `active` display, or the display under the `mouse` | `all` |
| `windows.switcher.hidden` | Include hidden apps | on |
| `windows.switcher.minimized` | Include minimized windows | on |
| `windows.switcher.windowless` | Include apps with no windows | on |
| `windows.switcher.pinned` | Apps always listed first; pinned apps that aren't running can be launched | none |
| `windows.switcher.excluded` | Apps never listed | none |
| `windows.switcher.size` | Icon size, 48 to 128 | 60 |
| `windows.switcher.titles` | Show names | on |
| `windows.switcher.badges` | Show Dock badges | off |
| `windows.switcher.window_drill` | Down arrow shows the selected app’s windows in a single-row grid | on |
| `windows.switcher.sticky` | Stay open after you let go of ⌘ | off |

**Blurred** softens window thumbnails and shows app names in place of window and tab titles. **Glass (Icons Only)** also shows app names and uses icon tiles without capturing windows. The title change applies across switcher layouts.

**Clear** and **Blurred** use **Screen Recording** access for thumbnails and show icon tiles when access is unavailable. In **Settings › Switcher**, set **Layout** to **Previews** and click **Allow Screen Recording…** when it appears. Enable Zwei in System Settings, then click **Check Access**.

Name apps by name or bundle identifier. All of these are on the **Switcher** page of Settings.

## Keep ⌘Tab in some apps

Some apps, such as remote desktop or virtual machine apps, need ⌘Tab themselves. Add them to **Keep Shortcut In** (`windows.switcher.passthrough`), and ⌘Tab goes to the app instead of the switcher while it's in front.

## Use a different shortcut

- Change `windows.switcher.trigger` to use another chord than ⌘Tab. A trigger without a modifier key opens a switcher that stays open until you choose. Clear the shortcut to keep the launcher commands and restore system ⌘Tab.
- `windows.hotkey.switcher` opens the switcher with search active. It has no shortcut by default.
- Turn the switcher off with `windows.switcher.enabled`, or run **Toggle App Switcher** from the launcher. ⌘Tab goes back to the macOS switcher.

## From the launcher

| Command | What it does |
| --- | --- |
| Switch Windows | Lists every window. ⌘W closes the selected window, ⌘M minimizes it |
| Show App Switcher | Opens the switcher with search active |
| Toggle App Switcher | Turns the switcher on or off |
| Switcher List Layout, Switcher Grid Layout, Switcher Window Previews | Change the layout |
