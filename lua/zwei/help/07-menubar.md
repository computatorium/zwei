---
icon: menubar.rectangle
summary: The Zwei icon, and status items for timers, battery, clocks, workflows and more.
---
# Menu Bar

Zwei puts its own icon in the menu bar, and packages can add status items: a Pomodoro timer, Caffeine, a battery meter, world clocks and others.

## The Zwei icon

Click the Zwei icon for:

- **Open Zwei**
- **Workflows**, which opens the workflow editor
- **Settings…**
- **Edit init.lua**
- **Reload**
- **Zwei Help**
- **Allow Accessibility…**, shown only while Zwei doesn't have Accessibility access
- **Quit Zwei**

To hide the icon, turn off **Show Zwei Icon** (`launcher.menu`) in Settings › Menu Bar. Open the launcher with its hotkey to get back to Settings.

## Turn status items on or off

Run **Menu Bar Items** in the launcher and press Return on an item to show or hide it. Or open Settings › **Menu Bar**. Each status item has a switch on the General tab, and its own tab with its options. The switch is the setting `bar.<id>`, for example `bar.battery`.

To remove an item quickly, hold ⌘ and drag it out of the menu bar. To rearrange items, hold ⌘ and drag them.

Settings › Packages groups each item with its owner. Status Items provides System Monitor, Battery and Focus; Media provides Now Playing; Workflows provides Workflows Menu; Clipboard provides Clipboard Menu. Turning an owner off hides its items.

## Status items

| Item | Shown at first | What it shows |
| --- | --- | --- |
| Pomodoro | Yes | A ring and the time left. Click for the timer panel; scroll over it to add or remove a minute |
| Caffeine | Yes | A cup while your Mac is kept awake. Click to turn it on or off |
| Agents | Yes, when AI tools are installed | Today's agent cost and active sessions |
| Battery | No | Time left or percent. The menu shows health, cycle count and temperature |
| World Clock | No | Times in other cities. Choose one to copy it |
| System Monitor | No | A live CPU, memory or network graph, and the busiest processes |
| Now Playing | No | The current track, scrolling. Hidden when nothing plays |
| Timer & Stopwatch | No | Countdown timers and a stopwatch with laps |
| Workflows Menu | No | Your workflows, favorites first, and running workflows |
| Clipboard Menu | No | Pinned and recent clipboard entries |
| Focus | No | The current Focus mode |

### Pomodoro

Run **Start Focus** (alias `focus`), **Start Break** (`brk`) or **Pomodoro** (`pomo`) from the launcher, or use the panel. Focus lasts 25 minutes, short breaks 5 and long breaks 15, with a long break every 4 sessions. Settings › Menu Bar › Pomodoro sets the look (`pomodoro.menu.style`: `ring`, `pie`, `time`, `ring+time` or `pie+time`) and what a click does (`pomodoro.menu.click`: `panel`, `menu` or `toggle`). The Pomodoro package's own settings cover durations, sounds, automatic breaks, and turning on Caffeine during focus.

### Caffeine

Run **Caffeinate** (`caf`), **Caffeinate for…** or **Decaffeinate** (`decaf`). By default Caffeine keeps the display and the system awake for an hour (`caffeine.duration`). It can also keep the Mac awake with the lid closed (`caffeine.lid.awake`), and stops by itself when the battery falls to 10% (`caffeine.stop.battery`). `caffeine.menu.show` chooses `always`, `active` (only while on) or `never`.

### World Clock

Run **World Clock** to see your clocks. Type a city, country or abbreviation such as `pst` to find a clock, and press Return to add it. On one of your clocks, ⌘T puts it first, where the menu bar title shows it, and ⌘Delete removes it. In `init.lua`, set the clocks with time zone names:

```lua
zwei.opt.worldclock.zones = { "America/Los_Angeles", "Europe/Berlin", "Asia/Singapore" }
```

`worldclock.title` shows the `first` city, `all` of them, or just an `icon`.

### Timer & Stopwatch

Run **Start Timer**, **Start Stopwatch** or **Cancel Timer**, or pick a preset from the menu. `countdown.sound` plays when a timer ends. A running timer or stopwatch keeps going when Zwei reloads or restarts.

## Make your own

A package adds a status item with its `bar` field, and a script can add one with `zwei.bar.add`. See [Lua Guide](lua.md#status-items).
