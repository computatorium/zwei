---
icon: exclamationmark.triangle
summary: Where script errors appear, how to open them at the line, and when they clear.
---
# Problems

When Lua code in your config, a package or a workflow fails with a bug, Zwei records it as a problem. Messages meant for you, such as "app not running", show as a toast instead and are not problems.

## See them

- The launcher footer shows **1 problem** or **N problems** in a warning color; click it. Turn this off with **Show Problems in Footer** (`advanced.problems`).
- Run **Problems** in the launcher.
- Run `zwei doctor` or `zwei reload` in Terminal. Both list the errors and exit 1 when there are any.

Each problem shows where it came from, the message and the traceback. **Copy** copies it all. **Open** opens the file at the failing line in your editor, when the error names one.

## What counts

A problem is an error with a file and line: a mistake in code. An action that fails that way also shows a toast. `zwei.fail(msg)` or `error(msg, 0)` raise a plain message, which shows only as a toast. Problems also come from startup and settings errors, timers, sources and views, menu bar items, workflows, and unreadable stored data (moved aside so Zwei can start).

Zwei keeps up to 30 problems and drops repeats. They clear on every reload, so after a fix run `zwei reload` and check again. Each problem is also written to the log; `zwei log` shows the end of it and **Open Log** opens it.

## For agents

The MCP server's `problems` tool returns the same list, and its `reload` tool returns the errors from that reload. See [Agents](agents.md) and [Troubleshooting](troubleshooting.md).
