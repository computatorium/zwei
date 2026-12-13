---
icon: doc.on.clipboard
summary: Find and paste anything you copied, pin favorites, and paste saved snippets.
---
# Clipboard and Snippets

Zwei remembers the text, links and files you copy, so you can paste them again later. Snippets are pieces of text you save once and paste whenever you need them.

## Paste something you copied earlier

1. Open the launcher and type `cb` (or `clip`), or search for **Clipboard History**.
2. Type to filter the history. The preview shows the whole entry.
3. Press Return to paste it into the app you were using. A group of copied files pastes together as files.

To open the history with one shortcut, set **Clipboard History** under Settings › Clipboard, or set `clipboard.hotkey.history`:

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
| ⌘L | Show in Large Type |
| ⌃Delete | Delete the entry |

Pinned entries stay at the top of the history in their own **Pinned** section and are never removed by age or the size limit. **Clear Clipboard History** asks for confirmation, then deletes both pinned and recent entries.

## Choose what's saved

| Setting | Default | What it does |
| --- | --- | --- |
| `clipboard.limit` | 200 | Entries kept, from 10 to 5000 |
| `clipboard.keep` | 7 days | How long recent entries are kept |
| `clipboard.max_size` | 16 MiB | Combined text size of recent entries |
| `clipboard.ignore_apps` | 1Password, Bitwarden, Keychain Access, Passwords | Apps whose copies are never saved (by name or bundle identifier) |
| `clipboard.files` | on | Save copied files |
| `clipboard.concealed` | off | Save items that apps mark as concealed, such as passwords |
| `clipboard.max_length` | 200,000 | Longest text saved, in bytes |
| `clipboard.paste` | on | Return pastes; when off, Return only copies |
| `clipboard.plain` | off | Always paste as plain text |

Copying the same thing again moves it to the top instead of adding a duplicate.

## Use snippets

Type `snip` or search for **Snippets**, pick one, and press Return to paste it as plain text. ⌘C copies the expanded snippet. **Copy Template** copies the original text with its placeholders.

To add snippets, open Settings › Clipboard and add rows to **Snippets**: a name, and the text to paste. Or set them in `init.lua`:

```lua
zwei.opt.clipboard.snippets = {
  Today = "{date}",
  Signature = "Best,\nAnna",
  Quote = "> {clip}",
}
```

Setting the option replaces the whole table, so include every snippet you want to keep.

| Placeholder | Becomes |
| --- | --- |
| `{date}` | Today's date, such as 2026-12-07 |
| `{time}` | The time, such as 14:05 |
| `{clip}` | What's on the clipboard now |

Snippets are pasted when you pick them; Zwei doesn't expand abbreviations as you type.

## Clipboard in the menu bar

The **Clipboard Menu** status item lists pinned and recent entries. Choose one to copy it, or press ⌘1 to ⌘9 while the menu is open. Turn it on in Settings › Menu Bar; `clipmenu.count` sets how many entries it shows. See [Menu Bar](menubar.md).

## Transform text

The Text package adds commands that work on the clipboard and on selected text:

- **Transform Clipboard** applies one of: Uppercase, Lowercase, Title Case, Trim Whitespace, Slug, Reverse, URL Encode, URL Decode, Base64 Encode, Base64 Decode, Format JSON, SHA-256 or Count.
- **Generate UUID** and **Generate Password** copy a new value. On **Generate Password**, press → to choose the length and allowed characters for this password. Settings › Text controls the defaults.
- **Large Type** shows text in huge letters across the screen.
- **Define Word** looks up a word.

## In Lua

```lua
zwei.clip.set("hello")          -- copy
local text = zwei.clip.get()    -- read
zwei.clip.paste("hello")        -- paste into the front app
zwei.on("clip.change", function() zwei.log("copied") end)
```

See [Lua API Reference](api.md#zwei-clip).
