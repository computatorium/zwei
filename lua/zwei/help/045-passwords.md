---
icon: key
summary: Copy 1Password logins and one-time codes, open Apple Passwords, and keep secrets out of the clipboard history.
---
# Passwords

The Passwords package finds 1Password items and opens Apple Passwords. Secrets it copies are marked concealed, stay out of the clipboard history, and are cleared after a while.

## 1Password

**Search 1Password** lists your items through the 1Password command-line tool, `op`. It needs `op` on your PATH, and in 1Password, Settings › Developer › **Integrate with 1Password CLI** turned on. The list is read again every five minutes; passwords are fetched only when you copy one.

| Shortcut | Action |
| --- | --- |
| Return | Copy Password |
| ⌘Return | Paste Password into the front app |
| ⌘U | Copy Username |
| ⌘O | Copy One-Time Code |
| ⇧⌘O | Open in 1Password |
| ⌘L | Open Website |

## Apple Passwords

Apple Passwords has no way for other apps to read items, so Zwei only opens it. **Search Apple Passwords** opens the app; with a search term it also copies the term, so you can press ⌘F in Passwords and paste. **Add Verification Code to Passwords** opens an `otpauth://` link in Passwords, taking it from the clipboard when one is there.

## Clearing copied secrets

**Clear Copied Secrets After** (`passwords.clear_after`, default 30 seconds, 0 for never) empties the clipboard after a copied password, username or code. If you copy something else first, Zwei leaves the clipboard alone. The clipboard history never saves concealed items unless you turn on `clipboard.concealed`, and it ignores copies made in 1Password, Bitwarden, Keychain Access and Passwords. See [Clipboard and Snippets](clipboard.md).

## In Lua

```lua
zwei.clip.copy(token, { concealed = true, clear = 30 })  -- copy a secret
local key = zwei.store.secret("api_key")                   -- read from the Keychain
zwei.kit.onepassword.otp { item = "GitHub" }               -- a one-time code
```

Store your own secrets with `zwei.store.secret` rather than in files. See [Lua API Reference](api.md#zwei-store).
