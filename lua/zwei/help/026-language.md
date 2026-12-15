---
icon: text.bubble
summary: Open an agenda, draft tasks, compare times, set timers and schedule actions in plain English.
---
# Natural Language

Type in the launcher. Check the title and the action beside Return before you run it. Use ⌘K for other actions.

## Start with a date

Type `tomorrow at 9`, `Friday 2–3pm` or `in 3 business days`. Return opens that day’s **Agenda**. Business days count Monday through Friday. Open Time shows gaps between timed events during your working hours. Pick a gap to draft an event for that interval. Adjust the hours, minimum length and all-day visibility in Agenda settings.

| Key on a date | Action |
| --- | --- |
| ⌘E | Draft an event |
| ⌘R | Draft a reminder |
| ⌘O | Show the day in your calendar app |
| ⌘⇧C | Copy the ISO date, time or interval |
| ⌘T on a duration like `in 20 minutes` | Start a timer |

Type `calendar events tomorrow`, `my next meeting`, `agenda this weekend` or `show my calendar for the next 5 days` to check your schedule. Agenda reads the Mac’s calendars. If access is missing, allow it or open the day in the calendar app.

## Drafts and reminders

| Try | What opens |
| --- | --- |
| `show reminders tomorrow`, `tasks due Friday` | A task list |
| `remind me to call Anna tomorrow at 10` | A reminder to review |
| `todo buy milk` | A task without a due date |
| `schedule lunch tomorrow at noon for an hour at Cafe` | An event with a place and duration |
| `schedule standup every weekday at 9:15 for 15 min` | A repeating event in Calendar |
| `email Anna about the trip` | A Mail draft |
| `text Sam saying running late` | A Messages draft |

Check dates, titles and destinations in the form. A Calendar event with no time lasts all day. Timed events default to an hour. Calendar and Reminders support daily, weekly, monthly and yearly repeats. For other schedules or apps, set repeats in the destination app. With Mail and Messages you choose a recipient if a name matches several people or addresses. Zwei leaves sending to you.

## Everyday actions

| Try | Result |
| --- | --- |
| `timer 10m called pasta`, `set an alarm for 6pm` | Start a countdown. Alerts require an awake Mac |
| `focus on reading for 25 minutes`, `keep awake for 1h` | Start Pomodoro or Caffeine |
| `set volume to 30%`, `unmute`, `turn on dark mode` | Change a system setting |
| `open Safari`, `switch to Mail`, `hide Music`, `quit Mail and Music` | Control apps |
| `quit all apps except Safari` | Review a quit request. Zwei and Finder stay open |
| `define chiaroscuro`, `how do you spell calendar` | Look up a word or check spelling |
| `translate bonjour from French into English`, `clipboard in French` | Open Google Translate with the text |
| `days until Christmas`, `January 31 + 1 month` | Calculate a date or interval |
| `time diff Paris`, `5pm ldn in sf`, `9am NYC in Tokyo on March 8 2027` | Compare or convert clock times |

When a city or local time has multiple matches, choose a zone or offset. `9am in Tokyo` converts Tokyo time to your time. `9am to Tokyo` converts in the other direction. Clock actions include copy, paste, pin and Agenda.

**Translate Selected Text**, **Translate Clipboard** and **Translate Text** let you pick a language first. Run a translation only if you want the text sent to Google Translate in a browser URL. Protected clipboard text stays private. Quote the word `"clipboard"` to translate it literally.

## Schedule an action

Try `hide Music in 20 minutes`, `dark mode on at sunset` or `mute volume every weekday at 7pm`. The first run and repeat interval must each be at least a minute away. Monthly schedules skip months without the chosen day.

**Scheduled Actions** keeps the schedule across restarts. Use ⌘E to change the date or repeat rule, ⌘Return to run now and Return to cancel. When a run is a minute or more late, Zwei skips it. A missed one-time action stays available to run, reschedule or dismiss. Repeats advance to the next occurrence.

## Options

| Setting | Key | Default |
| --- | --- | --- |
| Understand Plain English | `nl.enabled` | on |
| Tasks Go To | `nl.tasks` | `auto` uses Reminders. Also Todoist or Things |
| Events Go To | `nl.calendar` | `auto` uses Calendar. Also Fantastical |
| Use macOS Date Detection | `nl.native` | on |
| Match Paraphrases | `nl.semantic` | on |
| Use On-Device Embeddings | `nl.embeddings` | on |
| Suggest Spelling Fixes | `nl.spell` | on |
| Location for Sunrise and Sunset | `nl.location` | empty, times are approximate |
| Translation languages shown first | `nl.languages` | none |

In **Fantastical: Quick Add**, Return opens the draft for review. Press ⌘Return to add it immediately. Enable **Add Immediately on Return** in Fantastical settings to swap these actions.

## Your own sentences

Use the package’s `intents` field or call `zwei.nl.define`.

```lua
zwei.nl.define { "stretch for {d:duration}", id = "stretch",
  title = "Stretch for {d}", run = function(slots) zwei.toast("Stretch " .. slots.d .. "s") end }
```

Patterns take literal words, `[optional words]`, `(a|b)`, slots like `{name}` or `{name:type}` and choices like `{state:on/enable|off}`. Separate synonyms with `/` and choices with `|`. Slot types include `text word number duration date time period app apps folder file contact kind lang`. Add your own with `zwei.nl.slot`. See [Lua API Reference](api.md#zwei-nl).
