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
- **Permissions…** to review access and find the running copy of Zwei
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
| Battery | No | Time left or percent. The menu shows health, cycle count and temperature in °C or °F |
| World Clock | No | Times in other cities. Choose one to copy it |
| System Monitor | No | A live CPU, memory or network graph, and the busiest processes |
| Now Playing | No | The current track, scrolling. Hidden when nothing plays |
| Timer & Stopwatch | No | Countdown timers and a stopwatch with laps |
| Workflows Menu | No | Your workflows, favorites first, and running workflows |
| Clipboard Menu | No | Pinned and recent clipboard entries |
| Focus | No | The current Focus icon and optional mode name |

### Pomodoro

Run **Start Focus** (alias `focus`), **Start Break** (`brk`) or **Pomodoro** (`pomo`) from the launcher, or use the panel. Focus lasts 25 minutes, short breaks 5 and long breaks 15, with a long break every 4 sessions. Settings › Menu Bar › Pomodoro sets the look (`pomodoro.menu.style`: `ring`, `pie`, `time`, `ring+time` or `pie+time`) and what a click does (`pomodoro.menu.click`: `panel`, `menu` or `toggle`). The Pomodoro package’s settings cover durations, sounds, automatic breaks, pausing focus when the Mac sleeps and turning on Caffeine during focus.

Use **Set Focus Goal…** to name the work. You can also type `focus on the report for 30 minutes`. The panel shows completed sessions and time focused today. With overtime counting, time beyond zero belongs to the same round.

### Caffeine

Run **Caffeinate** (`caf`), **Caffeinate for…** or **Decaffeinate** (`decaf`). By default Caffeine keeps the display and the system awake for an hour (`caffeine.duration`). It can also keep the Mac awake with the lid closed (`caffeine.lid.awake`), and stops by itself when the battery falls to 10% (`caffeine.stop.battery`). `caffeine.menu.show` chooses `always`, `active` (only while on) or `never`.

### World Clock

Run **World Clock** to see your clocks. Type a city, country or abbreviation such as `pst` to find a clock, and press Return to add it. On one of your clocks, ⌘T puts it first, where the menu bar title shows it, and ⌘Delete removes it. In `init.lua`, set the clocks with time zone names:

```lua
zwei.opt.worldclock.zones = { "America/Los_Angeles", "Europe/Berlin", "Asia/Singapore" }
```

`worldclock.title` shows the `first` city, `all` of them, or just an `icon`.

### System Monitor

Choose CPU, CPU with memory, network speed or a text percentage. Set the refresh interval and how many processes to list. **Top Processes** shows process IDs, CPU usage and memory. Use **Search All Processes** for the full list. Force Quit asks before sending the request.

### Now Playing

Choose Music, Spotify or Automatic in Media settings. A playing track takes priority over a paused one in Automatic. Click the status item for artwork and playback controls. Right-click to copy the track, open the player or change tracks. Adjust the width, scrolling and artwork in settings. Opening the panel can fetch a Spotify cover.

The **Now Playing** launcher command also works with the status item hidden. It can skip forward or back by the interval you choose in Media settings.

Use **Sound Input** (`mic`) to choose the default microphone. **Mute Microphone** and **Unmute Microphone** act on that device when it supports mute. An app using a different input keeps its own setting.

### Timer & Stopwatch

Start several named timers alongside the stopwatch. Try `timer 8m called tea` or **Start Timer** and choose a preset. The menu bar shows the next timer and how many others remain. The **Timers** command lets you pause, resume, extend or cancel an individual timer. **Start Stopwatch** opens a running stopwatch’s controls, including laps.

Customize the presets, name display and completion sound in Timer & Stopwatch settings. Timers and the stopwatch survive reloads and restarts. The Mac must be awake to show an alert.

## Make your own

A package adds a status item with its `bar` field, and a script can add one with `zwei.bar.add`. See [Lua Guide](lua.md#status-items).
