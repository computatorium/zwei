---
icon: text.bubble
summary: Type plain English to add tasks and events, quit apps, convert times and schedule actions.
---
# Natural Language

The Natural Language package reads plain sentences in the search field and offers to do what they say. The matched words are highlighted, and the result shows what will happen. Press Return to do it.

## What you can type

| Type | Result |
| --- | --- |
| `tomorrow 9am` | The date and how far away it is; Return copies it |
| `remind me to call Anna tomorrow`, `todo buy milk` | A new task in Reminders, Todoist or Things |
| `lunch with Sam tomorrow noon for 1 hour`, `meeting standup monday 10am` | A new event in Fantastical or Calendar |
| `email Anna about the trip` | A draft in Mail; it is never sent |
| `text Sam saying running late` | A draft in Messages; it is never sent |
| `open Safari`, `quit Mail and Music`, `hide Music` | Open, quit or hide apps |
| `quit all apps except Safari`, `quit everything` | Quit apps; Zwei and Finder always stay |
| `switch to Mail` | Bring an app to the front |
| `translate hello to German`, `clipboard in French` | Google Translate |
| `days until christmas`, `what day is may 1` | Date maths |
| `what time is it in Tokyo`, `3pm London in Tokyo` | World clock |

Events need a time in the future and last an hour unless you say `for …`. When nothing matches, a paraphrase can still find a command (shown as **Suggested**), and a misspelled query gets a **Did you mean** row.

## Schedule an action

Add a time to quit, quit all or hide: `quit Music at 6pm`, `hide Music in 20 minutes`, `quit everything every weekday at 7pm`. The time must be at least a minute away. Return schedules it and shows **Scheduled**.

Scheduled actions survive restarts. Use “every other Monday”, “every month” or “every year” to repeat on a calendar schedule. Monthly schedules skip months without the selected day. **Scheduled Actions** lists them: Return cancels one, ⌘Return runs it now. If the scheduled action is no longer available or fails, a notification says so.

## Options

| Setting | Key | Default |
| --- | --- | --- |
| Understand Plain English | `nl.enabled` | on |
| Tasks Go To | `nl.tasks` | `auto` (Todoist, then Things, then Reminders) |
| Events Go To | `nl.calendar` | `auto` (Fantastical, then Calendar) |
| Use macOS Date Detection | `nl.native` | on |
| Match Paraphrases | `nl.semantic` | on |
| Use On-Device Embeddings | `nl.embeddings` | on |
| Suggest Spelling Fixes | `nl.spell` | on |
| Location for Sunrise and Sunset | `nl.location` | empty |

## Your own sentences

A package declares sentences in its `intents` field, or code calls `zwei.nl.define`:

```lua
zwei.nl.define { "focus for {d:duration}", "focus {d:duration}", id = "focus",
  title = "Focus for {d}", run = function(slots) zwei.toast("Focus " .. slots.d .. "s") end }
```

Patterns use literal words, `[optional words]`, `(a|b)`, slots `{name}` or `{name:type}`, and choices `{state:on/enable|off}` (`/` separates synonyms, `|` choices). Slot types: `text word number duration date time period app apps folder file contact kind lang`, plus your own from `zwei.nl.slot`. See [Lua API Reference](api.md#zwei-nl).
