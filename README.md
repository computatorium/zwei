# Zwei

Zwei is a Spotlight replacement for macOS 26 with a Command-Tab window switcher.

## Install

Build the latest GitHub release on macOS 26 or later. The installer checks for Swift 6.2, the macOS 26 SDK and Rust with `rust-docs`.

```sh
curl --proto '=https' -fsSL https://raw.githubusercontent.com/computatorium/zwei/main/site/install.sh | sh
```

Open Zwei from Applications. To remove it, run `zwei uninstall` or use the uninstall command printed by the installer.

### Build

From a checkout with the prerequisites installed, run `scripts/bundle.sh --install`.

## Launcher

<img src=".github/images/launcher.png" alt="Searching for s finds System Information, System Settings, and Safari." width="900">

Press **Command-Space**, type a name, and press **Return**. Press **Command-K** for more actions. If Spotlight uses Command-Space, check **Open Zwei** in the Zwei menu bar menu for the active shortcut.

## Switcher

<img src=".github/images/switcher.png" alt="Blurred previews for TextEdit, Activity Monitor, and Finder." width="900">

Choose **Allow Accessibility…** from the Zwei menu bar icon. Hold **Command**, press **Tab** to move between apps, and release Command to switch. For the view shown, choose **Previews** and **Blurred** in Switcher settings.

## Files

<img src=".github/images/folder.png" alt="Review Catalog shows an image, a text file, and a subfolder." width="900">

Choose **Browse Folders**. Select a folder and press **Right Arrow** to see what’s inside.

## Workflows

<img src=".github/images/workflow.png" alt="A hotkey opens Safari on the left and Notes on the right." width="900">

Choose **Workflows** from the menu bar icon to connect blocks or edit their Lua code.

<img src=".github/images/designer.png" alt="The Project Intake form shows project details and a Create Brief button beside the column inspector." width="900">

Choose **Design** to build a form. For more help, type `? snippets` in the launcher or choose **Zwei Help** from the menu bar icon.
