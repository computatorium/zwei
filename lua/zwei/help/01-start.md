---
icon: sparkles
summary: Open the launcher, search, run actions, and move around with the keyboard.
---
# Getting Started

Zwei is a keyboard launcher. Press a hotkey, type a few letters, and press Return to open an app, run a command, find a file or do a calculation. Everything you see in the launcher comes from packages written in Lua, so you can change or add to all of it.

## Choose permissions

On first launch, Zwei shows your shortcut and explains the permissions its features use. Choose **Allow…** beside a feature you want. You can choose **Done** without granting anything and still open apps, search commands and calculate.

Run **Permissions** in the launcher or choose **Permissions…** from the menu bar to change your choices. See [Permissions](permissions.md) for what each setting controls.

## What can I type?

| Type | You get |
| --- | --- |
| `saf` | Safari, or any app by a few letters of its name |
| `sysset` | System Settings; matching is fuzzy |
| `'invoice` | Files named like "invoice" |
| `~/Doc` | The folders under your home folder, as you type |
| `>git status` | Runs the command in Terminal; `>gi` also lists matching command-line tools |
| `=os.date()` | Evaluates Lua and shows the result |
| `cb` | Clipboard History |
| `agenda team` | Upcoming Calendar events matching “team” |
| `new quick note` | A Markdown editor for a new local note |
| `window layouts` | Saved positions for groups of windows |
| `lh`, `max` | Left Half or Maximize the front window |
| `g lua patterns` | A Google search; `wiki`, `gh`, `yt` and others work the same way |
| `tdm` | Toggle Dark Mode |
| `? alias` | Help about aliases |
| `quit pro` | **Quit Process**, to quit anything that's running |

## Open the launcher

Press **⌘Space** (Command-Space). If Spotlight owns it, Zwei tries **⌥Space** (Option-Space). Settings › General › Show Zwei and the Open Zwei menu item show the active shortcut. To give Zwei ⌘Space, change Show Spotlight search under System Settings › Keyboard › Keyboard Shortcuts › Spotlight, then click Try Again in Zwei. Press it again, or press Escape, to put the launcher away. You can also click the Zwei icon in the menu bar and choose **Open Zwei**.

To use another shortcut, open Settings (⌘,) and change **Show Zwei** on the General page, or set it from Terminal:

```sh
zwei config set launcher.hotkey "cmd+space"
```

The launcher closes by itself when you click elsewhere. Turn off `launcher.hide_on_blur` to keep it open.

## Search for anything

Start typing. Zwei matches what you type against the names of apps, commands, files, windows, clipboard entries and more, and puts the best matches first. Matching is fuzzy, so `sysset` finds System Settings.

- Results you choose often rise to the top. Zwei also learns which result you pick for a given search.
- When the field is empty, press ↓ or Tab to see **Suggestions**. Favorites appear first.
- The last rows let you search the web with the engines you chose.
- Type a sum such as `24*7`, a conversion such as `5 km to mi` or `20 usd to eur`, or a question such as `15% of 80`, `days until dec 25` or `time in Tokyo` to see the answer as the first result. Return copies a calculation. Type `tomorrow at 4pm` to open Agenda for that day. See [Quick answers](search.md#quick-answers).

See [Search and Files](search.md) for prefixes, file search and ranking.

## Run an action

Press **Return** to run the selected result's main action. The footer at the bottom of the launcher shows what Return will do.

Most results have more actions. Press **⌘K** (or right-click the row) to open the actions menu. It lists the main action first, then the others with their shortcuts. You can press those shortcuts directly without opening the menu. For example, on a file:

| Shortcut | Action |
| --- | --- |
| ⌘Return | Reveal in Finder |
| ⌘Y | Quick Look |
| ⇧⌘C | Copy Path |
| ⌘Delete | Move to Trash |

Press **⌘1** to **⌘9** to run the first nine results directly. In the ⌘K menu, type part of an action’s name to find it inside a group. The path above the match shows where it lives.

## Keep a result or search

Press **⌥⌘F** on a result to add or remove a favorite. Reorder favorites with ⌥⌘↑ and ⌥⌘↓. On a command, app, saved search, workspace, quicklink or saved text transform, use ⌃⌘A to add an alias or ⌃⌘H to set a global hotkey. Manage these shortcuts in Settings › Search.

- **⌘S** saves the current search under a name. Choosing it restores the query. The text is stored in `init.lua`, so leave out private details.
- **⌃R** opens Recent Searches. With the main field empty, ↑ recalls the last query you used. This history lasts until reload or quit. A leading space skips it. Shell commands, Lua expressions and verification links are also skipped.
- Settings › Search › Personal lists favorites, saved searches and hotkeys. Set **Recent Searches in Memory** to zero in General to turn off session history.

## Move around

| Key | What it does |
| --- | --- |
| ↓ or ⌃N | Next result |
| ↑ or ⌃P | Previous result |
| ⌃J and ⌃K | Next and previous, when `keys.vim` is on (the default) |
| Tab | The result's Tab action, such as opening a folder inside Zwei; otherwise the next result |
| ⇧Tab | Previous result |
| Page Up and Page Down | Move a page at a time |
| Escape | Go back one level, then clear the search, then close |
| Delete on an empty field | Go back one level |
| ⌘Escape | Go straight back to the top level and clear the search |
| ⇧⌘I | Show or hide the preview pane |
| ⌘, | Open Settings |
| ⌘W | Close the launcher |

Some results open a list of their own, such as Clipboard History or Packages. Type to filter it, and press Escape to go back.

The navigation, actions, home, settings and close keys are settings under **Keys** in Settings. Tab, Page Up, Page Down, Escape and Delete are fixed. The footer and menus show your shortcut.

## Use aliases

An alias is a short word that jumps straight to one command. Type the whole alias and its command comes first. Zwei ships with many, for example:

| Alias | Command |
| --- | --- |
| `cb` or `clip` | Clipboard History |
| `lh`, `rh`, `max` | Left Half, Right Half, Maximize |
| `tdm` | Toggle Dark Mode |
| `zs` | Settings |
| `ec` | Edit Config |
| `rl` | Reload Config |
| `ws` | Workspaces |
| `emoji` | Search Emoji |

To add your own, open Settings › Search › **Aliases & Keywords** and add a row to the Aliases table. Aliases work for commands (by title or id) and for apps (by name).

You can also give a command an alias in Lua:

```lua
zwei.command { "Open Downloads", alias = "dl", run = function() zwei.open("~/Downloads") end }
```

## Use keywords

A keyword is a word you type, followed by a space, that switches the search to one source. Keywords are mapped to prefixes:

| Keyword | Becomes | Searches |
| --- | --- | --- |
| `f`, `find`, `file`, `open` | `'` | Files |
| `sh`, `cmd` | `>` | Shell commands |
| `lua` | `=` | Lua expressions |
| `google`, `wiki`, `github`… | `g`, `w`, `gh`… | The web |

So `f invoice` searches files for "invoice", and `wiki lua` searches Wikipedia. When the whole text also names an app or command, such as `find my` for Find My, the normal results stay and the keyword search is a row below them; type the prefix itself (`'my`) to search files only. Edit the Keywords table in Settings › Search › **Aliases & Keywords**.

## Quick Notes and Agenda

Run **New Quick Note** to write Markdown. Press ⌘S to save or Escape to keep an unfinished draft for this session. **Resume Quick Note Draft** lets you choose among open drafts. Starting a new note or appending text from the clipboard, a selection or a snippet opens an editor for review.

**Search Quick Notes** matches titles and the first 8 KiB of recent notes. **Search Quick Note Contents** checks the first 1 MiB of every note, including older ones. Type `is:pinned` to narrow the search. Use ⌘K to pin, append, rename or save a note as a snippet. Press ⌘Return to paste the note into the previous app.

Notes live in the `notes` folder inside Zwei’s data directory by default. Choose another folder in **Settings › Quick Notes** to work with existing Markdown files. Press ⇧⌘S when editing a note to save a copy. If someone changes the file while you’re writing, **Save a Copy** keeps both versions.

Open **Agenda** to grant Calendar access. Search event titles or calendars, press Return to show the day in Calendar, or use ⌘K to join a meeting or copy its link. **Settings › Agenda** controls the date range and whether ended or all-day events appear.

## Open a workspace

Run **Create Workspace** to group apps, files, folders and websites. Add apps with ⌘I, files with ⌘O, folders with ⇧⌘O and websites with ⌘L. Use ⌘R to choose running apps. Reorder the list with the arrow buttons, name it, and press ⌘S.

Type the name and press Return to open everything. Use → to open just one item or ⌘E to edit the group. In Settings › Workspaces choose which item comes to the front. You can also run **Save Running Apps as Workspace** or add selected files and web links with **Add to Workspace**.

## Quicklinks

Run **Create Quicklink** to save a URL, file or folder. Give it an optional alias to recall it quickly, or choose an app in **Open With**. Put `{q}` in a destination to supply a value each time you open it. For example, a link to `https://docs.rs/releases/search?query={q}` with alias `rust` opens a search when you type `rust serde`.

Use `{argument:Project}` and `{argument:Issue}` to prompt for two values. A repeated name reuses its value. The editor shows a sample destination. You can also use `{date}`, `{time}` and `{selection}`. A link with `{clipboard}` asks before including clipboard text.

Run **Quicklinks** to browse saved links. Open a link’s action menu with ⌘K to edit or delete it.

## Act on a selection

Run **Selection Actions** to use text selected in the previous app or files selected in Finder. Assign a shortcut under **Zwei › Hotkeys** in Settings to open the same menu directly from other apps. Use **Clipboard Actions** to start with whatever is on the clipboard.

Available actions depend on the selection. You can save a URL or single file as a quicklink, use text with a quicklink that takes input, or copy a URL with common tracking parameters removed.

## Get help

- Type `?` followed by a question or topic, such as `? snippets`, to search this Help from the launcher. A question like `how do I add an alias` also shows Help results at the bottom of the main search.
- Choose **Zwei Help** from the menu bar icon, or from the Help menu while a Zwei window is open.
- In Terminal, run `zwei help <topic>`.

## Next steps

- [Search and Files](search.md)
- [Switcher](switcher.md), which replaces ⌘Tab
- [Clipboard and Snippets](clipboard.md)
- [Settings and init.lua](settings.md)
