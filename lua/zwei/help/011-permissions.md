---
icon: hand.raised
summary: Choose which macOS features Zwei can use, check access and understand updates.
---
# Permissions

Run **Permissions**, choose **Permissions…** from the Zwei menu bar icon or open **Settings › General › Review Permissions…**. All access is optional. Select **Allow…** to ask macOS, or **Settings…** to review a previous choice. You can open an **Allowed** row to revoke access.

## What each permission does

| Permission | When to enable it |
| --- | --- |
| Accessibility | You want the window switcher, window controls, selection actions or automatic paste into another app. |
| Screen Recording | You want window previews, screenshots or text recognition on screen. The Glass switcher works without it. |
| Paste from Other Apps | You use clipboard history. macOS may ask when Zwei first reads copied items. |
| Notifications | You want alerts for timers, workflows or updates. |
| Calendars | You want Agenda to show upcoming events or create calendar events. |
| Reminders | You want to see, create or complete reminders. |
| Contacts | You want to find people by name, phone number or email address. |
| Automation | You run commands that control other apps. macOS asks separately for each target app. |
| Files and Folders | You want to search protected locations such as Desktop, Documents or Downloads. macOS asks when Zwei accesses a location. |
| Full Disk Access | A feature needs protected data, such as the current Focus status. This grants broad access. Leave it off for everyday use. |

For Automation and Files and Folders, run the relevant command once if Zwei is missing from the list. **Settings…** also appears for controls that macOS manages separately. It does not mean access was denied.

## After an update

Keep one copy of Zwei in the same Applications folder. Use **Show in Finder** to locate the running copy. Zwei checks access when you return from System Settings. Choose **Check Again** to refresh it manually. Reopen the app only if macOS asks.

macOS owns these decisions. Developer ID releases use a consistent signing identity so macOS can recognize updates. Local builds use ad hoc signing by default, which can change with every build. Switching from a local build to a signed release can require a fresh approval.
