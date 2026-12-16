---
icon: cpu
summary: How the macOS app calls the Rust engine and who owns each buffer.
---
# Native Bridge

The Swift app calls the engine through the C interface in `CZwei`. Lua packages use the [Lua API](api.md) directly.

## Startup and shutdown

Call `zwei_init` once on the main thread. A result of 0 means the engine started. A result of 1 means another instance handled the request, 2 means startup failed, and 3 means the other instance did not reply.

The host can receive a wake request on any thread. Schedule `zwei_pump` on the main thread to deliver pending work. Call `zwei_shutdown` once before exit to finish quit handlers and pending writes.

## Safety

Keep engine calls on the main thread. Keep input buffers alive for the entire call.

- `zwei_call` accepts a method name and JSON arguments as NUL-terminated UTF-8 strings or null pointers. The caller owns the returned JSON string.
- `zwei_free` accepts a null pointer or a string returned by `zwei_call`. Free each returned string exactly once.
- `zwei_draw` needs a NUL-terminated UTF-8 target and writable pointers for the length and animation flag. The engine owns the display list. Read or copy it before the next draw and never pass it to `zwei_free`.
