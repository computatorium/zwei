---
icon: point.3.connected.trianglepath.dotted
summary: Build automations from blocks in the visual editor, or write them as Lua.
---
# Workflows

A workflow is a chain of blocks: a trigger that starts it, then steps that pass data along, such as reading the selection, running a shell command, asking a question or showing a notification. You build workflows in the visual editor, and each one is saved as a small Lua file you can also edit by hand.

## Create a workflow

1. Open the launcher and run **New Workflow** (alias `nwf`), or click + in the editor.
2. Type a name. Zwei creates a workflow with a **Command** trigger wired to a **Toast**, and opens it in the editor.
3. Add steps, wire them together, and click **Run** (⌘R) to try it.

Changes to the graph and Lua code save automatically. When you edit a form, click **Save Design** to save it.

To open the editor later, run **Workflow Editor**, or run **Workflows** (alias `wf`) and pick a workflow. You can also choose **Workflows** from the Zwei menu bar icon.

## The editor

Choose a workflow in the sidebar. Right-click it to run, enable or disable, rename, duplicate, or delete it. You can also open it in a text editor, show it in Finder, or copy its path. A warning icon marks a workflow with errors. A dimmed workflow is disabled.

In the toolbar, choose **Graph** to connect blocks or **Design** to build a form. Choose **Lua** to see the code on its own or alongside either view.

In Graph, use the toolbox to find blocks and the inspector to edit the selected block. **Tidy Up** arranges the blocks. **Zoom to Fit** brings the whole graph into view.

### Add blocks

- Double-click a block in the toolbox, or drag it onto the canvas.
- Type in **Search Blocks**, use ↑ and ↓, then press Return.
- Pick a category beside the blocks, or choose **List** in **View Options**. Right-click a block to add it to **Favorites**. Favorites also appear in the canvas's **Add Step** menu.
- Double-click empty canvas, or press Space or Return, to search for a block.
- Drag from a block's output and drop on empty canvas to add a block that's already connected.

When a block is selected, a new block is placed to its right and connected to it. Blocks for apps that aren't installed are dimmed.

### Collect values with a form

Try **Collect Project Brief** in Templates, or add a **Designed Form** block to your workflow and switch to **Design**. Each workflow can have one designed form. Use **Initialize Form** if an older block is empty.

Select a field and give it a **State Key** such as `project`. Choose **Submit** for the button’s **On Click** or the field’s **On Return**. The next block can use `{input.project}`. **Cancel** passes the original input through the `no` output. **Preview** tests the form without running the rest of your workflow.

If the form changed in Lua while you were editing, use **Save Form Draft as JSON** in the Design actions menu to keep your tree before reverting.

### Pass text from the launcher

For a workflow named **Say Hello**, set the **Command** title to `Say Hello`, connect its output to **Toast**, and set the Toast text to `Hello from {input}`.

Open the launcher, type `Say Hello Ada`, select **Say Hello**, and press Return. The toast reads **Hello from Ada**. To enter text separately, select the command, press →, type `Ada`, then press Return. Escape cancels. Pressing Return on the command title alone runs it with empty input.

For a shorter invocation, set the Command block's **Alias** to `hi` and type `hi Ada`. Aliases in Settings › Search can also target the command.

The Lua view shows the same connection:

```lua
local flow = require "zwei.flow"
local f = flow.new { name = "Say Hello" }

local trigger = f:command { "Say Hello", alias = "hi" }
local toast = f:toast { "Hello from {input}" }

f:wire(trigger, toast)

return f
```

### Connect blocks

Drag from an output port to another block. Drag from an input port to detach its wire. Triggers and passive blocks (notes and groups) have no inputs.

Click and drag a wire to bend it; double-click a bend to remove it. Option-drag a wire to change its curve. Right-click a wire to insert a step, straighten it or delete it.

### Edit a block

Select a block to edit it in the inspector: its name and each of its fields. Lists take one item per line. Click **fx** next to a field to type a Lua expression instead of a fixed value.

### Canvas shortcuts

| Key | What it does |
| --- | --- |
| Delete | Delete the selected blocks or wire |
| ⌘Z and ⇧⌘Z | Undo and redo, including Lua edits |
| ⌘C, ⌘X and ⌘V | Copy, cut and paste blocks (pasting workflow Lua adds its blocks) |
| ⌘A | Select all blocks; Shift-click adds or removes one; drag on empty canvas to select a group |
| ⌘D | Duplicate the selected blocks with the wires between them |
| ⌘R | Run |
| ⌘L | Tidy Up |
| ⌘0 | Zoom to Fit |
| ⌘= and ⌘- | Zoom in and out |
| Space or Return | Add a block after the selection |
| ⌘K | Choose an output and connect it to a new or existing block |
| Escape | Deselect |

Scroll or Option-drag to pan; pinch or ⌘-scroll to zoom. Drag any selected block to move the whole selection. Blocks snap to the grid; hold ⌘ while dragging to place them freely. Drag blocks onto the toolbox to delete them.

## Run and debug

**Run** saves the workflow and runs its **Run Manually** blocks, or all triggers if there are no manual starts. While the editor is open, each block lights up as it runs: yellow while running, then the accent color when done, with a pulse along the selected output. A block that fails turns red and its error appears in a banner. Hover a block to see the last value it produced.

From Terminal:

```sh
zwei flow run ~/.config/zwei/flows/clean-downloads.lua --input "hello"
zwei flow check ~/.config/zwei/flows/*.lua
```

The CLI runs the file as saved on disk. It waits for that run and reports its result or error. Running a file outside your workflows folder does not register its hotkeys or timers. Open Zwei first for workflows that need dialogs or the current selection.

After **Secret**, a secret **Ask** prompt or an app action marked secret, Zwei hides values in traces and withholds the final result from the CLI and MCP. **Copy** and **Paste** mark private clipboard contents as concealed and use the password clearing interval. Explicit output blocks such as **Log** and **Toast** still show what you send them.

## Triggers

| Block | Starts the workflow |
| --- | --- |
| Run Manually | When you click Run |
| Hotkey | When you press a shortcut globally, only in one app or everywhere except that app |
| Command | When you choose it in the launcher. It appears under Workflows and gets what you typed |
| Every | On an interval, such as `1h` |
| Time of Day | At a time, such as `09:00`, every day, on weekdays or on weekends |
| Event | On wake, sleep, screen lock and unlock, appearance change, display change or Space change |
| App Event | When an app launches, quits or comes to the front |
| Clipboard Changed | When you copy something |
| Folder Changed | When files change in a folder |
| Link | When a `zwei://route?input=…` link is opened and you allow it |

A workflow can have several triggers. In **Hotkey**, choose an **App** to keep the shortcut available to other apps. **Except this app** reverses the filter. Set **Input** to **app name** or **bundle id** to pass the front app to the first block.

The **Pomodoro Focus** template listens to `pomodoro.start` and `pomodoro.stop` for work sessions. Create a Shortcut called **Set Focus** that accepts `on` or `off` as text. Both Focus steps use **Managed**, which needs Full Disk Access to check Focus status. It leaves an existing Focus alone and turns off the mode it enabled when the session pauses, ends or is skipped. Changing to a different mode leaves that mode active.

## Blocks

Blocks are grouped in the toolbox: **Triggers, Input, Logic, Lists, Text, Data, Files, Apps, System, Web** and **Output**. A few worth knowing:

- **Input**: Selection, Clipboard, Ask, Choose from List, Confirm, Form, Choose File.
- **Logic**: If, If / Else If, Switch, For Each, Repeat, While, Try, Run in Parallel, First to Finish, Wait, Debounce, Throttle, Set Variable, Run Workflow, Return and Lua.
- **Apps**: an **App Action** for every action of every app kit: Music, Safari, Notes, Reminders, Finder, git and many more.
- **Output**: Notification, Toast, Large Type, Copy, Speak, Sound.

The full list with every field is in the [Block Reference](blocks.md).

### Ports

Every block has an output called `out`. Some have more:

- Selection continues on `no` when nothing is selected.
- If, Confirm, Filter and similar tests continue on `no` when the test fails.
- For Each, Repeat and While run their body from `out`, then continue on `done`.
- Try runs its body from `out` and continues on `err` if it fails.
- Switch and If / Else If have one output per case, plus `no`.

An output wired to several blocks runs them at the same time. Blocks such as **Open App** and **Wait** continue even when a trigger sends no value. Cancelling an input prompt ends that path unless the block has a cancel output.

### Text and values

Text fields expand placeholders in braces:

| Placeholder | Value |
| --- | --- |
| `{input}` | What the previous block produced |
| `{input.path}` | A field of the input |
| `{var.name}` or `{name}` | A variable set with Set Variable |
| `{count}` | The number of items in the input |
| `{clip}` | Clipboard text, blank for private or temporary copies, ignored apps, sign-in codes and headless runs. Use **Clipboard** to explicitly read the clipboard. |
| `{date}`, `{time}`, `{now}` | The current date and time |
| `{flow}` | The workflow's name |

Add a filter after a bar: `{input|url}`, `{input|upper}`. The filters are `url`, `upper`, `lower`, `trim`, `title`, `slug`, `base64`, `html`, `json`, `sh`, `q` and `len`.

Test fields, such as an If block's, are Lua expressions. `input` is the value, `num` is `tonumber(input)`, and variables are available by name: `num > 10`, `input:find("error")`.

## The file

Workflows are Lua files in `~/.config/zwei/flows/`. After editing files outside Zwei, run **Reload Config** to refresh their triggers.

```lua
local flow = require "zwei.flow"
local f = flow.new { name = "Search Selection", icon = "magnifyingglass" }

local key = f:hotkey { "ctrl+alt+s" }
local selection = f:selection {}
local check = f:when { "type(input) == 'string'" }
local search = f:open { "https://duckduckgo.com/?q={input|url}" }
local none = f:toast { "Nothing selected" }

f:wire(key, selection, check, search)
f:wire(selection.no, none)
f:wire(check.no, none)

return f
```

- `flow.new { … }` sets the name and icon. `disabled = true` keeps the triggers off.
- Each `local name = f:kind { … }` is one block. Positional values come first, then `key = value`.
- `f:wire(a, b, c)` connects blocks in order. `check.no` picks the `no` output.
- Any other code, such as a helper function, is kept as it is. Editing in the graph rewrites only the lines it changes, so your comments and formatting stay. Settings computed in Lua, such as `flow.new(opts)`, are left alone; change them in Lua.
- Zwei keeps block positions in a `--[[ zwei:layout … ]]` comment at the end. Leave it alone.

`zwei flow fmt <file>` rewrites a file in the canonical form the editor writes; `zwei flow check <file>` executes the file's top-level Lua to check its blocks and connections. Check only files you trust. It exits with an error if it finds a problem.

For custom blocks, see [Lua Guide](lua.md#status-items-previews-and-workflows).

## Workflows in the menu bar

Turn on **Workflows Menu** in Settings › Menu Bar to run workflows from the menu bar. Add favorites by name to `flowmenu.favorites` to list them first; the rest go in **All Workflows**.
