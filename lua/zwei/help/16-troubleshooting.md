---
icon: wrench.and.screwdriver
summary: Check permissions, shortcuts and configuration errors.
---
# Troubleshooting

## Grant permissions

Use **Allow Accessibility…** in the Zwei menu bar menu to open the relevant System Settings pane. Enable Zwei under **Privacy & Security › Accessibility** for window controls and the switcher. If window previews are missing, check the screen recording setting as well.

## Check configuration

Run `zwei reload` after editing your Lua files. Read any reported script errors, then run `zwei doctor` to check the engine and its paths. Open [Settings and init.lua](settings.md) for configuration help.

## A command isn't found

Zwei runs commands with your login shell's PATH. It reads it at launch, at most once an hour, so after you add a folder to PATH in your shell's config, quit and reopen Zwei. Check what Zwei sees with `=zwei.proc.path()` in the launcher. A tool installed into a folder Zwei already knows shows up right away.

## Shell completions

`zwei install` adds completions for fish, zsh (Homebrew's site-functions), bash (with bash-completion) and nushell. For another setup, print them with `zwei completions zsh`, `bash`, `fish` or `nu`.
