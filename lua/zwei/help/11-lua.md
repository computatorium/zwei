---
icon: chevron.left.forwardslash.chevron.right
summary: Create packages, status items, previews and workflows in Lua.
---
# Lua Guide

Zwei loads `~/.config/zwei/init.lua` at startup. Keep personal settings and short scripts there. Use a package for commands, workflow blocks or other features you want to share. Run `zwei editor install <editor>` to set up your editor and `zwei pkg new sample` for a package scaffold.

## Status items

Call `zwei.bar.add` from your configuration, or declare a `bar` field in a package. Supply a title or icon and a menu. Keep the returned handle to update or remove an item. See [Menu Bar](menubar.md) and the [Lua API Reference](api.md#zwei-bar).

## Previews

Register a preview from a package, or let a source return a preview with each item. Use a text preview for short content or a file preview for the built-in viewer. See [Search and Files](search.md) and the [Lua API Reference](api.md).

## Workflows in Lua

Start with `require "zwei.flow"` and `flow.new`. Create blocks on the flow, connect them with `f:wire(...)` and return the flow. Register a custom block with `flow.kind`. Use `zwei flow check <file>` to validate a workflow, and explore the [Block Reference](blocks.md) for available kinds.
