# Zwei

Zwei is a keyboard launcher for macOS 26. It replaces Spotlight and the Command-Tab app switcher.

## Install

The installer builds Zwei from source code on your Mac. You must have macOS 26 or later. The installer checks for the Apple developer tools and Rust. If a tool is missing, the installer tells you how to install it.

```sh
curl --proto '=https' -fsSL https://raw.githubusercontent.com/computatorium/zwei/main/site/install.sh | sh
```

The installer installs Zwei in your Applications folder and starts Zwei. The installer also adds the `zwei` command to `~/.local/bin`. If the `zwei` command is not available in your shell, add `~/.local/bin` to your PATH.

To update or repair Zwei, run the install command again. You can also run `zwei update`. Zwei checks for new releases automatically. When a new release is available, Zwei shows a notification. Click the notification to install the update.

To remove Zwei, run `zwei uninstall`. If you cannot run the `zwei` command, add `-s uninstall` after `sh` in the install command. To move your settings and data to the Trash, add `--purge` to the uninstall command.

## Launcher

<img src=".github/images/launcher.png" alt="The launcher shows System Information, System Settings, and Safari as the first results for s." width="900">

Press **Command-Space** to open the launcher. Type the name of an app or a command. Press **Return** to do the main action of the selected result. Press **Command-K** to see more actions.

If Spotlight uses Command-Space, Zwei tries to use **Option-Space**. To open the Zwei menu, click the Zwei icon in the menu bar. The **Open Zwei** item in the Zwei menu shows the active shortcut.

For help, click **Zwei Help** in the Zwei menu. You can also type `?` and a topic in the launcher, for example `? snippets`.

## Switcher

<img src=".github/images/switcher.png" alt="The switcher shows blurred previews of TextEdit, Activity Monitor, and Finder." width="900">

Accessibility access is necessary for the switcher. If Zwei does not have this access, click **Allow Accessibility…** in the Zwei menu. To open the switcher, hold **Command** and press **Tab**. Press **Tab** again to go to the next app. Release **Command** to switch to the selected app.

For the view in the image, open the **Switcher** page in Settings. Set **Layout** to **Previews**. Set **Window Preview Style** to **Blurred**. Screen Recording access is also necessary for window previews.

## Files

<img src=".github/images/folder.png" alt="The launcher shows the contents of the Review Catalog folder: an image, a text file, and a folder." width="900">

Type `Browse Folders` in the launcher. Press **Return**. Select a folder. Press **Right Arrow** to see the contents of the folder.

## Workflows

<img src=".github/images/workflow.png" alt="When you press a hotkey, this workflow opens Safari on the left and Notes on the right." width="900">

Click **Workflows** in the Zwei menu. In the toolbar, click **Graph** to connect blocks. Click **Lua** to edit the Lua code of the workflow.

<img src=".github/images/designer.png" alt="The designer shows the Project Intake form. The inspector on the right shows the properties of a column." width="900">

In the toolbar, click **Design** to edit a form for the workflow.
