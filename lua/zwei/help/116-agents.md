---
icon: sparkle
summary: Launch coding agents in a folder, set them up for Zwei, and follow sessions and spend.
---
# Agents

The Agents package starts coding agents in your terminal and connects them to Zwei, so they can read its guide, look up the API and test what they write.

## Harnesses

Zwei knows Claude Code, Codex, pi, omp, Hermes, OpenCode, Cursor Agent and Gemini. A harness is available when its command is on your PATH. **Preferred Harness** (`agents.harness`, default Claude Code) is listed first.

- **Ask an Agent…** asks what to do, which harness, and which folder (your config, a package, a recent project or any folder), then starts the agent there with your request.
- **Agent Harnesses** lists them. **Launch** opens one in a folder. **Set Up Zwei** runs the corresponding `zwei editor install <target>` command, with `cursor` as the target for Cursor Agent.
- The **Open in** menu on folders (see [Develop](develop.md)) lists the harnesses too.

| Harness | Setup |
| --- | --- |
| Claude Code, Codex | Skill and MCP server |
| pi | Skill |
| Gemini, OpenCode, Cursor Agent | MCP server |
| omp, Hermes | Launch only |

Launch and resume use the project's existing agent instructions. The terminal is the one in Settings › Advanced (`launcher.terminal`). **Set Up the Zwei MCP Server Before Launching** (`agents.mcp`) runs setup for supported MCP harnesses that need it. Hermes and OpenCode ask you to paste the first prompt from the clipboard.

## Sessions, usage and runs

These need the `ax` command (agent tricks). Without it, Zwei offers to copy its install command.

- **Agent Sessions**: today's sessions with harness, model, cost and tokens; recent ones are marked **Active**. Return continues a session (Claude Code and Codex resume it; others start again in the project).
- **Agent Usage**: spend, tokens and hourly rate, by model, provider, tool and harness, plus plan limits. Switch between Today, Last 7 Days, Last 30 Days and All Time.
- **Agent Runs**: saved `ax` runs from recent projects. Return shows progress; **Resume Run** continues one in a terminal.
- **Agents** opens all of these in one view.

The **Agents** menu bar item shows today's spend and the number of active sessions, and lists them. It hides when `ax` isn't installed. Turn it off with `agents.bar`; `agents.refresh` sets how often it updates (default 120 seconds).

## What agents get

`~/.config/zwei/AGENTS.md` is the guide for writing Zwei packages. `zwei mcp` gives an agent tools to evaluate Lua, reload, query the launcher, read problems and the log, search the types and the help, and read the builtin source. See [Lua Guide](lua.md) and [CLI Reference](cli.md).
