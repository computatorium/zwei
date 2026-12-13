---
icon: hammer
summary: Open your config and packages in an editor, terminal or agent, read builtin source, and start a package.
---
# Develop

The Develop package collects the commands for working on Zwei itself: your config, your packages, and the builtin source to learn from.

## Commands

| Command | What it does |
| --- | --- |
| **Open Config Folder** | Opens `~/.config/zwei` with **Open Folders With** |
| **Open init.lua** | Opens `init.lua` in your editor |
| **Open Package Folder** | Lists your config and each package folder |
| **Open Package in Zwei** | Opens an installed package's source in Zwei's editor |
| **View Builtin Source** | Lists the builtin packages; opens a read-only copy of their source |
| **Browse Package Examples** | Example packages: copy the Lua, or make a local package from one (⌘Return) |
| **New Package…** | Asks for a name, creates the package, opens it and reloads |

Return opens a folder with **Open Folders With** (`develop.open_with`, default Finder). Press → on a folder for **Open in**: Finder, VS Code, Zed, Cursor, Neovim, TextMate, Xcode, Terminal and iTerm, then the coding agents. Apps that aren't installed are dimmed with the reason.

Opening the config or a package folder in VS Code, Zed, Cursor or Neovim first runs `zwei editor setup` there, so completion and type checking know the Zwei API. **View Builtin Source** writes its copy with `zwei editor source`; both need the `zwei` command.

## Next steps

- Write the package: [Lua Guide](lua.md) and [Packages](packages.md).
- Let an agent write it: [Agents](agents.md).
- Check it: `zwei reload`, then [Problems](problems.md).
