---
icon: wrench.and.screwdriver
summary: Check permissions, shortcuts and configuration errors.
---
# Troubleshooting

## Grant permissions

Use **Allow Accessibility…** in the Zwei menu bar menu to open the relevant System Settings pane. Enable Zwei under **Privacy & Security › Accessibility** for window controls and the switcher. If window previews are missing, check the screen recording setting as well.

## Check configuration

Run `zwei reload` after editing your Lua files. Read any reported script errors, then run `zwei doctor` to check the engine and its paths. Open [Settings and init.lua](settings.md) for configuration help.
