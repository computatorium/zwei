---
icon: sparkle
summary: Launch coding agents in a folder, set them up for Zwei, and follow sessions and spend.
---
# Agents

The Agents package starts coding agents in your terminal and connects them to Zwei, so they can read its guide, look up the API and test what they write.

## Harnesses

Zwei knows Claude Code, Codex, pi, omp, Hermes, OpenCode, Cursor Agent and Gemini. A harness is available when its command is on your PATH. **Preferred Harness** (`agents.harness`, default Claude Code) is listed first.

- **Ask an Agent…** asks what to do, which harness, and which folder (your config, a package, a recent project or any folder), then starts the agent there with your request.
- **Ask an Agent About Selection…** works from the launcher or Universal Actions. Review and edit the selected text, link or file paths before you launch. Files use the first item’s folder. For text, choose a working folder. The preferred harness is selected if available. Change the harness or folder in the draft, then press ⌘Return to launch. Cancel to keep the draft local.
- **Agent Harnesses** lists them. **Launch** opens one in a folder. **Set Up Zwei** runs the corresponding `zwei editor install <target>` command, with `cursor` as the target for Cursor Agent.
- The **Open in** menu on folders (see [Develop](develop.md)) lists the harnesses too.

| Harness | Setup |
| --- | --- |
| Claude Code, Codex | Skill and MCP server |
| pi | Skill |
| Gemini, OpenCode, Cursor Agent | MCP server |
| omp, Hermes | Launch only |

Launch and resume use the project's existing agent instructions. The terminal is the one in Settings › Advanced (`launcher.terminal`). **Set Up the Zwei MCP Server Before Launching** (`agents.mcp`) runs setup for supported MCP harnesses that need it. If setup fails, the launch stops. Review the reported conflict or turn off automatic setup to launch without it.

Hermes and OpenCode ask before replacing your clipboard so you can paste the prompt. Other harnesses receive it as a terminal argument, which can appear in shell history. Review sensitive content before launching. Responses appear in the terminal.

## Sessions, usage and runs

These need the `ax` command (agent tricks). Without it, Zwei offers to copy its install command.

- **Agent Sessions**: today's sessions with harness, model, cost and tokens; recent ones are marked **Active**. **Continue Session** resumes Claude Code or Codex by ID. **Start New in Project** starts a fresh conversation.
- **Agent Usage**: spend, tokens and hourly rate, by model, provider, tool and harness, plus plan limits. Switch between Today, Last 7 Days, Last 30 Days and All Time.
- **Agent Runs**: saved `ax` runs from recent projects. Return shows progress; **Resume Run** continues one in a terminal. Select an assignment to preview and copy its reported output. Retry failed project history from the first row.
- **Agents** groups prompts, activity and setup. When `ax` is unavailable, select **Set Up Agent Activity** to copy the install command.

The **Agents** menu bar item shows today's spend and the number of active sessions, and lists them. It hides when `ax` isn't installed. Turn it off with `agents.bar`; `agents.refresh` sets how often it updates (default 120 seconds).

## What agents get

`~/.config/zwei/AGENTS.md` is the guide for writing Zwei packages. `zwei mcp` gives an agent tools to evaluate Lua, reload, query the launcher, read problems and the log, search the types and the help, and read the builtin source. See [Lua Guide](lua.md) and [CLI Reference](cli.md).
