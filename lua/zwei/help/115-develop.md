---
icon: hammer
summary: Open your config and packages in an editor, terminal or agent, read builtin source, and start a package.
---
# Develop

Open **Developer Tools** (alias `develop`) to search config, package, source and color tools together. Each command also works directly from the launcher.

## Commands

| Command | What it does |
| --- | --- |
| **Color Contrast Checker** | Compares text and background colors, suggests a passing text color and copies hex, RGB or CSS |
| **Open Config Folder** | Opens `~/.config/zwei` with **Open Folders With** |
| **Open init.lua** | Opens `init.lua` in your editor |
| **Open Package Folder** | Lists your config and each package folder |
| **Open Package in Zwei** | Opens an installed package's source in Zwei's editor |
| **View Builtin Source** | Lists the builtin packages; opens a read-only copy of their source |
| **Browse Package Examples** | Example packages: copy the Lua, or make a local package from one (⌘Return) |
| **New Package…** | Asks for a name, creates the package, opens it and reloads |

Return opens a folder with **Open Folders With** (`develop.open_with`, default Finder). Press → on a folder for **Open in**: Finder, VS Code, Zed, Cursor, Neovim, TextMate, Xcode, Terminal and iTerm, then the coding agents. Apps that aren't installed are dimmed with the reason.

From a package folder, press ⌘Return to edit its source inside Zwei or choose **Ask an Agent About This Folder…** to review an editable prompt. A package example with a **Local copy** badge opens that source with ⌘Return.

In the source editor, use **Find Module** to filter by path. ⌘S saves the active module and reloads Zwei. **Revert** reloads a module from disk after confirmation. Closing the editor includes unsaved modules hidden by the filter. Press ⌃Space to complete a name, F1 for symbol information or F8 for the next issue.

Opening the config or a package folder in VS Code, Zed, Cursor or Neovim first runs `zwei editor setup` there, so completion and type checking know the Zwei API. **View Builtin Source** writes its copy with `zwei editor source`; both need the `zwei` command.

Preview editor and agent setup with `zwei editor install <target> --dry-run`. Add `--json` for each target’s planned changes. If an existing MCP entry conflicts, review it before trying again. **New Package…** and **Create Local Package** leave existing folders untouched.

## Check color contrast

Choose two colors or enter `#RGB`, `#RRGGBB` or `rgb(r, g, b)`. For selected color text, open Universal Actions and choose **Check Color Contrast**. Switch between [WCAG AA](https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html) and [AAA](https://www.w3.org/WAI/WCAG22/Understanding/contrast-enhanced.html). Use **Large text** for type at least 18 pt, or 14 pt in bold. The checker compares opaque sRGB colors using the full ratio. If the pair fails, try the suggested text color or change the background. Choose the default level in **Settings → Develop**.

## Next steps

- Write the package: [Lua Guide](lua.md) and [Packages](packages.md).
- Let an agent write it: [Agents](agents.md).
- Check it: `zwei reload`, then [Problems](problems.md).
