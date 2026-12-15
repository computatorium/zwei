---
icon: key
summary: Copy 1Password logins and one-time codes, open Apple Passwords, and keep secrets out of the clipboard history.
---
# Passwords

The Passwords package finds 1Password items and opens Apple Passwords. Secrets it copies are marked concealed, stay out of the clipboard history, and are cleared after a while.

## 1Password

**Search 1Password** lists your items through the 1Password command-line tool, `op`. It needs `op` on your PATH, and in 1Password, Settings › Developer › **Integrate with 1Password CLI** turned on. Reopen the search to refresh the list. Zwei asks for a password only when you choose Copy or Paste.

| Shortcut | Action |
| --- | --- |
| Return | Copy Password |
| ⌘Return | Paste Password into the front app |
| ⌘U | Copy Username |
| ⇧⌘U | Paste Username |
| ⌘O | Copy One-Time Code |
| ⇧⌘Return | Paste One-Time Code |
| ⇧⌘O | Open in 1Password |
| ⌘L | Open Website |

Before pasting a password, username or code, put the insertion point in the destination field and open Zwei. Allow Zwei in System Settings › Privacy & Security › Accessibility. If the app, window, field or clipboard changes during authorization, Zwei can cancel the paste. Copy and paste manually if Zwei cannot verify the destination.

## Apple Passwords

**Search Apple Passwords** opens the app. Enter a site or account name to copy it, then press ⌘F in Passwords and paste. Zwei does not read items from Apple Passwords.

**Add Verification Code to Passwords** sends a confirmed `otpauth://totp/` or `otpauth://hotp/` link directly to Passwords. An eligible link on the clipboard fills the private prompt. If the clipboard is protected, enter the link yourself.

## Clearing copied secrets

Run **Clear Copied Secret** to remove the last concealed value copied by Zwei, including generated passwords. A newer copy stays untouched.

**Clear Copied Secrets After** (`passwords.clear_after`, default 30 seconds, 0 for never) empties the clipboard after a copied password, username or code. If you copy something else first, Zwei leaves the clipboard alone. Zwei marks these copies transient as well as concealed, so they skip its history even when `clipboard.concealed` is on. See [Clipboard and Snippets](clipboard.md).

## In Lua

```lua
zwei.clip.copy(token, { concealed = true, clear = 30 })  -- copy a secret
local key = zwei.store.secret("api_key")                   -- read from the Keychain
zwei.kit.onepassword.otp { item = "GitHub" }               -- a one-time code
```

Store your own secrets with `zwei.store.secret` rather than in files. See [Lua API Reference](api.md#zwei-store).
