---
icon: arrow.down.circle
summary: How Zwei checks for and installs new versions, and how packages are updated.
---
# Updates

Zwei checks for a new version and tells you when one is out. Builtin packages ship inside the app and update with it. Packages you installed from git update separately.

## Update Zwei

- Run **Check for Updates** in the launcher. Zwei says it is up to date, or posts a notification **Zwei X is available**; click it to update.
- Run **Update Zwei** to check and install in one step.
- Or run `zwei update` in Terminal. `zwei update --check` only reports; `--force` reinstalls the current version.

The update downloads the release for your Mac, checks its SHA-256 checksum, then quits Zwei, installs the new version and opens it again. If an update fails, a notification gives the reason; `~/Library/Logs/Zwei/install.log` has the details. Updates need the `zwei` command, which the installer adds.

Source installations can build a release when there is no ready-made app for your Mac. That takes a few minutes and needs the macOS 26 SDK, Swift 6.2 or later and Rust. A Developer ID installation needs a signed update. For Homebrew installations, run `brew upgrade --cask zwei`.

Zwei reuses the latest verified download and keeps source and build caches under `~/Library/Caches/Zwei`. To refresh the source and build caches, run the site installer with `--clean`.

## Settings

Settings › Updates:

| Setting | Key | Default |
| --- | --- | --- |
| Check for Updates Automatically | `updates.check` | on |
| Install Updates Automatically | `updates.auto` | off |
| Update Feed | `updates.feed` | empty (GitHub releases) |

Automatic checks run 30 seconds after launch and then every 6 hours. Each new version is announced once. With **Install Updates Automatically** on, Zwei installs without asking, and tries again at the next check if an install fails.

## Update packages

Packages are never updated automatically. Run `zwei pkg update` to pull every package installed from git, or `zwei pkg update <name>` for one. Linked folders (`zwei pkg add ./folder`) are left alone. Zwei reloads when something changed. See [Packages](packages.md).

## Remove Zwei

`zwei uninstall` removes the app and the `zwei` command. `zwei uninstall --purge` also moves your settings, packages and data to the Trash. If you installed with Homebrew, use `brew uninstall --cask zwei`.
