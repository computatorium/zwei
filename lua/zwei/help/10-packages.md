---
icon: shippingbox
summary: Install, turn on and off, update and remove packages, and write your own.
---
# Packages

Almost everything in Zwei is a package: apps search, files, the clipboard, windows, the switcher's commands, Pomodoro, the games. A package is a folder with an `init.lua` that returns a table describing its commands, sources, settings and menu bar items. Builtin packages ship inside Zwei; you can install more and write your own.

## See your packages

- Open Settings › **Packages**. Packages are grouped into families: Search, System, Time & Tasks, App Integrations, and Develop & Automate. Each has a switch. Click ⋯ on a row for its options, its source, **Open in Editor**, **Reveal in Finder** and **Uninstall**.
- Or run **Packages** (alias `pkg`) in the launcher. Return turns the selected package on or off.
- Or run `zwei pkg list` in Terminal.

A package that can't run on your Mac, for example because an app it needs isn't installed, shows a warning with the reason. Its commands appear dimmed with the reason, and often with a fix such as **Copy Install Command** or **Open Privacy Settings**.

### Browsers

Open **Browsers** in Settings › Packages to choose your browsers: Safari, Google Chrome, Arc, Brave, Microsoft Edge, Vivaldi, Chromium, Opera, Opera GX, Orion, Firefox, Zen, LibreWolf, Waterfox and Floorp. Beta, Dev, Canary and Nightly builds count as their browser. Zwei detects installed browsers.

- **Search Tabs** searches the tabs of every running browser except the Firefox family, grouped by browser and window. Open tabs also appear in the main search.
- **Include Tabs Marked Private** (`browsers.private_tabs`) is off by default. Some browsers do not report private windows. The same preference applies in the switcher.
- **Search Browser History** and **Search Bookmarks** cover the Chromium and Firefox families. **Bookmarks in Main Search** (`chrome.bookmarks`) adds bookmarks to the main search.
- **Chromium Profile** (`chrome.profile`) picks the profile to read, by folder or name. Leave it empty to use the profile you used last.
- **Switch Browser Profile**, **New Private Window**, **Copy Tab URL**, **Copy Tab as Markdown Link** and **Open Tab in Another Browser** act on the browser you used last.
- **Browser Actions** lists every action of each enabled browser.

The first time Zwei reads a browser, macOS asks whether Zwei may control it. If you declined, allow Zwei in System Settings › Privacy & Security › Automation. Your Web search engines and links are available in Search settings.

Existing package-disable settings still apply. If an older configuration disabled Chrome, run `zwei pkg enable chrome` to clear that restriction. Chrome also needs to be on in Browsers. The same enable command works with `nowplaying`, `clipmenu`, or `flowmenu` to restore the corresponding feature. Its owner and menu bar switch control when it appears.

### Screenshot

Run **Screenshot Region**, **Screenshot Window** or **Screenshot Full Screen**. By default, macOS lets you pick a region or window, or captures the main screen. Zwei saves the PNG to your Desktop. Change these defaults in Settings › Packages › **Screenshot**.

For one capture, press ⌘C to copy, ⌘S to save or ⌘I to open in the `im` viewer via `pst`. The `pst` backend uses its picker for regions, captures the focused window for **Screenshot Window** and includes all screens for **Screenshot Full Screen**. Install `pst` on your PATH and a matching version of `im` if you want the viewer.

### Workspaces and Emoji

**Workspaces** opens related apps, folders, files and web links as a group. See [Open a workspace](start.md#open-a-workspace). **Search Emoji** works locally. Type `:wave` to try it. See [Find an emoji](search.md#find-an-emoji).

### Games

Open **Play a Game** to see scores, controls and unfinished boards for **Tic-Tac-Toe**, **Connect Four** and **Chess**. Press ⌘Return to play against the computer or ⇧⌘Return for a friend. Each opponent has a separate board and these shortcuts keep your default opponent unchanged.

Use the arrows and Return, number keys, or the mouse. Escape cancels a selection or leaves the game. Reopen the game to resume an unfinished board in the same session. ⌘N starts over, ⌘Z undoes a move and ? shows a hint.

Click **More**, press ⌘K or right-click to choose difficulty, first move, appearance or **Two Players**. Chess offers **Copy Moves** and **Copy Position as FEN**. Use Q, R, B or N to promote a pawn. Wins, draws, losses and streaks are kept per game. In **Settings → Games** you can resize the board, change move highlighting and disable automatic resume.

## Install a package

Packages are installed from GitHub, any git address, or a folder on your Mac:

| Source | Example |
| --- | --- |
| GitHub | `user/repo` |
| Git | `https://example.com/me/zwei-notes.git` |
| Folder | `~/Projects/my-package` |

Type the source into the field at the top of Settings › Packages, run **Install Package** in the launcher, or use Terminal:

```sh
zwei pkg add user/repo
zwei pkg add ~/Projects/my-package
```

- A git package is cloned into `~/.local/share/zwei/plugins/<name>`.
- A folder is linked, not copied, so your edits take effect when you reload. This is the way to develop a package.
- The package needs an `init.lua` at its top level.
- The name comes from the repository or folder, without a `zwei-` prefix or `-zwei` suffix.

## Turn packages on and off

Use the switch in Settings › Packages, Return in the **Packages** list, or:

```sh
zwei pkg disable pomodoro
zwei pkg enable pomodoro
```

Turned-off packages are listed in `packages.disabled`. Turning off a package removes its commands, sources, shortcuts and menu bar items.

## Update and remove

```sh
zwei pkg update          # update every git package
zwei pkg update notes    # update one
zwei pkg rm notes        # remove it
```

Zwei fetches the upstream revision, checks its `init.lua` syntax and only accepts fast-forward updates. Only install packages you trust. Loading a package runs its Lua.

Removing a linked package leaves the original folder in place. Other packages move to `removed-packages` inside your data folder. The CLI prints the recovery path. To restore one, move it back under `plugins` with its original name and run `zwei reload`. Builtin packages can be turned off but not removed.

## Write your own

1. Create a package:

   ```sh
   zwei pkg new hello
   ```

   This writes `~/.local/share/zwei/plugins/hello/init.lua`, with one option and one command to start from, and a `.luarc.json` so your editor completes the Zwei API. **New Package…** in Settings › Packages does the same.

2. Open the folder in your editor. Run `zwei editor install vscode` (or `nvim`, `zed`) once for completion and type checking.

3. Edit `init.lua`, save, and run `zwei reload`. It prints any errors and exits with an error code if there are some.

4. Try it in the launcher, or from Terminal with `zwei query hello` and `zwei run "Hello: Say Hello"`.

A minimal package:

```lua
---@type zwei.Package
return {
  name = "hello",
  title = "Hello",
  icon = "symbol:hand.wave",
  options = {
    { "greeting", "Hello", title = "Greeting" },
  },
  commands = {
    { "Say Hello", run = function() zwei.toast(zwei.opt.hello.greeting) end },
  },
}
```

The option appears in Settings automatically, as `hello.greeting`.

You don't need a package for small things. The same table works in `init.lua` with `zwei.package { … }`, and single commands with `zwei.command { … }`.

The [Lua Guide](lua.md) gives an overview, and the [Lua API Reference](api.md) lists every function.

## Requirements

A package or a command can say what it needs with `needs`. Zwei checks it and shows the reason when something is missing, so your code doesn't have to:

```lua
needs = { "app:Music", "cli:ffmpeg", "perm:accessibility" }
needs = { any = { "app:Safari", "app:Google Chrome" } }
```

| Kind | Example | Met when |
| --- | --- | --- |
| `app:` | `app:Music`, `app:com.apple.Music` | The app is installed |
| `cli:` | `cli:jq` | The command is on your login shell's PATH |
| `perm:` | `perm:accessibility`, `perm:screen`, `perm:automation`, `perm:disk` | Zwei has the permission |
| `hw:` | `hw:battery`, `hw:lid` | The Mac has it |
| `os:` | `os:26` | macOS is at least that version |
| `host` | `host` | The app is running, not a headless engine |
| `pkg:` | `pkg:clipboard` | That package is on |
| `opt:` | `opt:files.root` | That setting is on |
| `shortcut:` | `shortcut:Resize Image` | That Shortcut exists |
| `kit:` | `kit:music` | That app kit is available |

## Share a package

Push the folder to a git repository with `init.lua` at its root. Others install it with `zwei pkg add you/repo`.
