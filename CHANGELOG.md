# Changelog

## 0.3.2

- Review optional permissions on first launch or anytime from the launcher, menu bar or Settings.
- The installer prefers signed releases when available. This release builds from source, so macOS may ask for access again.
- Find the Lua API reference in Help and use the simplified download page at [zwei.cesa.casa](https://zwei.cesa.casa).

## 0.3.1

- Capture a region, window or full screen with macOS or `pst`. Save a PNG, copy it to the clipboard or open it directly in `im` through `pst`.
- File operations reject ambiguous paths. `zwei.fs.rm` only removes files, links and empty folders. Use `zwei.fs.trash` for nonempty folders.
