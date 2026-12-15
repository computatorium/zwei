---
icon: square.grid.3x2
summary: Replace Command-Tab with a searchable app and window switcher.
---
# Switcher

The switcher replaces ⌘Tab. It shows your apps or windows, lets you search them, and can quit, hide, close or minimize without leaving the keyboard.

The switcher needs **Accessibility** access. If Zwei doesn't have it, choose **Allow Accessibility…** from the Zwei menu bar icon. See [Troubleshooting](troubleshooting.md#grant-permissions).

Choose **Review Window Access…** in Settings › Switcher to check permissions and locate the running copy of Zwei. Clear and blurred previews also need Screen Recording. Glass previews work without it.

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
| Arrow keys | Move by item or row. In a single-row grid, ↓ opens the selected item; ↑ from the top row goes back |
| Page Up, Page Down | Move by five |
| Home, End | Select the first or last item |
| 1 to 9 | Switch to that item |
| A letter | Jump to the next item whose name starts with it |
| Return | Switch |
| / | Search |
| \` (backtick) | Show the selected app's windows, or cycle through them |
| \\ | Open the selected item: an app's windows, or a window's tabs |
| Q | Quit the app (⌥Q force quits) |
| H | Hide or show the app |
| W | Close the window |
| M | Minimize or restore the window |
| F | Toggle full screen |
| N | Switch to the app and make a new window (⌘N) |
| Escape | Clear the search, go back one level, or close |

Right-click an item to see its actions. On an app, W, M and F target the window shown in its preview. You can also click an item, hover to select, and scroll to step through items. When the switcher stays open, clicking outside closes it.

## Search in the switcher

Press **/** while the switcher is open, then type. Zwei matches app names and, when **Clear** and **Show Window Titles** are enabled, window titles. Once search is open, ⌘V pastes the first line. Queries are limited to 256 Unicode scalars. With **Launch Apps from Search** on (`windows.switcher.launch`), apps that aren't running appear too, so you can start them from the switcher.

`windows.switcher.search` decides how search starts:

- `key`: press the search key first (`windows.switcher.search_key`, `/` by default).
- `type`: typing filters right away. Hold ⇧ with a letter for the action keys above.
- `off`: no search.

While you search, the switcher stays open after you let go of ⌘.

## Windows and tabs

Press **\\** (or ↓ in a single-row grid) to go one level deeper. An app with several windows opens its windows; a window, or an app with one window, opens that window's tabs. A small number on an item shows how many windows or tabs it holds. The top of the switcher shows where you are; Escape, ↑ from the top row, or a click on that line goes back one level. Let go of ⌘ to switch to the selected window or tab.

Tabs come from Safari, Orion, Chrome, Brave, Edge, Vivaldi, Chromium, Opera, Opera GX and Arc. The first time, macOS asks whether Zwei may control the browser. In the previews layout, a window's front tab shows a fresh window capture. Other tabs can show their last capture while it is cached. Zwei checks that a browser tab still matches your selection before switching. If the tab has closed or can no longer be identified, open the list again. Turn on **Browser Tabs as List Rows** (`windows.switcher.tabs`) to include tabs in list layouts and searches. Space, display and minimized-window filters apply to tabs. When a filter is active, Zwei omits tabs it can’t match to a window.

Zwei leaves out windows the browser marks as private. You can change this in Settings › Browsers › Include Tabs Marked Private. Some browsers omit this information.

When you select a window, Zwei unhides the app, restores the window if minimized, and checks that it came forward. Give Zwei Accessibility access in System Settings › Privacy & Security so it can raise a specific window.

In an empty tab list, press Return to retry. If Zwei can’t tell two browser windows apart and no window filters are active, press ⌥Return to see all of that browser’s tabs.

Other apps with a native tab bar, such as Finder, Terminal, Ghostty, TextEdit and Preview, show their tabs through Accessibility access. If a window has no tab bar, nothing happens. A tab still opens if its title changes; if tabs are added, closed or moved before you switch, Zwei tells you it couldn't switch, so open the list again. Full-screen tab bars may be unavailable.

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
| `windows.switcher.titles` | Show tile labels and use window and tab titles in lists and search | on |
| `windows.switcher.badges` | Show Dock badges | off |
| `windows.switcher.window_drill` | ↓ opens windows and tabs in a single-row grid | on |
| `windows.switcher.sticky` | Stay open after you let go of ⌘ | off |

**Blurred** softens window thumbnails and shows app names in place of window and tab titles. **Glass (Icons Only)** also shows app names and uses icon tiles without capturing windows. The title change applies across switcher layouts, breadcrumbs and VoiceOver labels. The switcher follows your theme's motion settings and macOS Reduce Motion.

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
| Switch Windows | Lists every window. ⌘W closes the selected window, ⌘M minimizes it. Tab or → on a browser window lists its tabs |
| Show App Switcher | Opens the switcher with search active |
| Toggle App Switcher | Turns the switcher on or off |
| Switcher List Layout, Switcher Grid Layout, Switcher Window Previews | Change the layout |
