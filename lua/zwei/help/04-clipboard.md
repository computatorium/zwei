---
icon: doc.on.clipboard
summary: Find and paste anything you copied, pin favorites, and paste saved snippets.
---
# Clipboard and Snippets

Zwei remembers the text, links and files you copy, so you can paste them again later. Snippets are pieces of text you save once and paste whenever you need them.

## Paste something you copied earlier

1. Open the launcher and type `cb` (or `clip`), or search for **Clipboard History**.
2. Search by content, file path or app. Try `from:Safari type:link`, `type:file report` or `is:pinned`. The first 120 matches appear, with pins first.
3. Press Return to paste it into the app you were using. A group of copied files pastes together as files.

To open the history with one shortcut, set **Clipboard History** under Settings › Clipboard or assign `clipboard.hotkey.history` in Lua.

```lua
zwei.opt.clipboard.hotkey.history = "cmd+shift+v"
```

## Actions on an entry

| Shortcut | Action |
| --- | --- |
| Return | Paste (or Copy, when **Paste on Select** is off) |
| ⌘C | Copy without pasting |
| ⇧⌘Return | Paste as plain text |
| ⌘P | Pin or unpin |
| ⌘E | Edit before pasting as plain text |
| ⌘S | Save as a snippet |
| ⌘L | Show in Large Type |
| ⌃Delete | Delete the entry |

Press ⌘K to find more clips from the same app, start a **New Quick Note** or **Append to Quick Note**. You can review the text before saving. **Combine Clipboard Items** lets you select from the first 30 ordinary entries, then edit, copy or paste the combined text. Each entry starts on a new line.

Pinned entries stay at the top of the history and are exempt from age and size limits. **Clear Recent Clipboard History** keeps your pins. **Clear Clipboard History** deletes pinned and recent entries. Both actions ask for confirmation.

## Choose what's saved

| Setting | Default | What it does |
| --- | --- | --- |
| `clipboard.limit` | 200 | Entries kept, from 10 to 5000 |
| `clipboard.keep` | 7 days | How long recent entries are kept |
| `clipboard.max_size` | 16 MiB | Combined text size of recent entries |
| `clipboard.ignore_apps` | 1Password, Bitwarden, Keychain Access, Passwords | Exclude copies by app name or bundle identifier |
| `clipboard.files` | on | Save copied files |
| `clipboard.concealed` | off | Save items that apps mark as concealed, such as passwords |
| `clipboard.max_length` | 200,000 | Longest text saved, in bytes |
| `clipboard.paste` | on | Return pastes; when off, Return only copies |
| `clipboard.plain` | off | Always paste as plain text |

Copying the same thing again moves it to the top instead of adding a duplicate. **Pause Clipboard History** stops saving new items for 5, 15 or 60 minutes. Run it again to resume early. Reloading or quitting ends the pause.

When a copy has no source label, Zwei estimates the source from the active app. Background copies can be misattributed. Leave **Keep Concealed Items** off unless you want sensitive values saved as plain text on disk. With it on, `type:concealed` finds masked entries. Their contents stay out of previews, snippets and notes. Copies made by Zwei, transient items and verification links beginning with `otpauth://` skip history.

## Use snippets

Type `snip` or search for **Snippets**. Press Return to paste, ⌘C to copy, or ⌘Return to review and edit the expanded text first. Press ⌘K and choose **Use in Quick Note** to start a draft. **Copy Template** keeps the original placeholders.

Run **New Snippet**, press ⌘E to edit one, or ⌘D to duplicate it. Press ⌘S to save. You can also use **Save as Snippet** on a Quick Note, a clipboard entry or selected text. Snippets are stored as plain text in `init.lua`. Keep secrets in a password manager.

```lua
zwei.opt.clipboard.snippets = {
  Today = "{date}",
  Signature = "Best,\nAnna",
  Quote = "> {clip}",
  Greeting = "Hi {ask:Name|friend},\n\nMeet me {choice:When|today|tomorrow}.",
}
```

Setting the option replaces the whole table, so include every snippet you want to keep.

| Placeholder | Becomes |
| --- | --- |
| `{date}` | Today's date, such as 2026-12-07 |
| `{time}` | The time, such as 14:05 |
| `{clip}` | Current unprotected clipboard text |
| `{selection}` | Selected text in the previous app |
| `{ask:Name}` | A field named Name |
| `{{date}}` | The literal text `{date}` |

In Greeting, the Name field starts with “friend” and When offers two choices. Repeat a field name to reuse the same answer. Cancel to leave the clipboard untouched. Answers are used for this expansion only. Zwei expands snippets when you choose them, without watching for abbreviations as you type.

## Clipboard in the menu bar

The **Clipboard Menu** status item lists pinned and recent entries. Choose one to copy it, or press ⌘1 to ⌘9 while the menu is open. Turn it on in Settings › Menu Bar. `clipmenu.count` sets how many recent entries it shows below your pins. See [Menu Bar](menubar.md).

## Transform text

Open **Transform Text** to combine operations. Press ⌘L to add a step and use the buttons beside a step to reorder or remove it. The result updates as you edit. Press ⌘Return to copy or ⇧⌘Return to paste. Save the steps with ⌘S and load them with ⌘O. **Saved Text Transforms** lets you reuse the steps on fresh text.

The Text package also works directly with the clipboard and selected text.

- **Transform Clipboard** previews operations such as changing case, cleaning up lines, encoding URLs, formatting JSON and computing a SHA-256 hash.
- **Generate UUID** and **Generate Password** copy a new value. On **Generate Password**, press → to choose the length and allowed characters for this password. Settings › Text controls the defaults.
- **Large Type** shows text in huge letters across the screen.
- **Define Word** previews a local dictionary entry. Open the word in Dictionary or copy its definition.

## In Lua

```lua
zwei.clip.set("hello")               -- copy
local text = zwei.clip.safe_text()   -- nil for protected content
zwei.clip.paste("hello")             -- paste into the front app
zwei.on("clip.change", function() zwei.log("copied") end)
```

See [Lua API Reference](api.md#zwei-clip).
