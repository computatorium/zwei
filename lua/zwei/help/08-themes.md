---
icon: paintpalette
summary: Pick a theme, change colors, size, position, fonts and motion, or make your own theme.
---
# Themes and Appearance

The launcher uses Liquid Glass by default. A theme changes its material and colors in one step; every part of a theme can then be adjusted on its own.

## Choose a theme

Run **Themes** in the launcher and press Return on one. The launcher stays open, so you can try several in a row. Or choose a theme in Settings › Appearance › Theme, or in Terminal:

```sh
zwei theme              # list themes, ● marks the current one
zwei theme nord
```

Zwei comes with these themes:

| Kind | Themes |
| --- | --- |
| Glass and blur | `glass` (the default), `clear`, `tinted`, `frost`, `aqua`, `spotlight`, `mono`, `aurora` (violet clear glass), `popover` (a small menu at the pointer), `hud` (a dense dark blur), `zen` (text only, centered) |
| Solid | `graphite`, `paper`, `ink`, `newsprint` (serif, inverted selection), `phosphor` (green terminal), `high_contrast` |
| Editor palettes | `catppuccin_latte`, `catppuccin_frappe`, `catppuccin_macchiato`, `catppuccin_mocha`, `nord`, `dracula`, `solarized_light`, `solarized_dark`, `gruvbox_light`, `gruvbox_dark`, `tokyo_day`, `tokyo_night`, `rose_pine_dawn`, `rose_pine`, `one_light`, `one_dark`, `github_light`, `github_dark`, `everforest_light`, `everforest`, `kanagawa_lotus`, `kanagawa` |
| Classic | `rofi` (a centered list), `dmenu` (a bar across the top of the screen) |

Glass themes follow the macOS appearance unless they set a scheme. Editor palettes are solid, so their colors look as they do in the editor.

A setting you change yourself always wins over the theme. To go back to the theme's value, right-click the setting and choose **Reset to Default**.

## Colors and material

In Settings › Appearance › **Theme**:

| Setting | Values |
| --- | --- |
| `appearance.scheme` | `auto` (follow macOS), `light`, `dark` |
| `appearance.material` | `glass`, `clear`, `blur`, `solid` |
| `appearance.opacity` | Background opacity, 0 to 1 |
| `appearance.accent`, `appearance.tint`, `appearance.background` | Colors |
| `appearance.text`, `appearance.text_secondary`, `appearance.separator` | Colors |
| `appearance.selection` | `subtle` (a light fill), `accent` (a solid fill), `outline` |
| `appearance.selection_color` | The fill for `accent` and the outline for `outline`; the accent color if empty |
| `appearance.selection_text` | Text on an `accent` selection; black or white, whichever reads better, if empty |

Colors are hex: `#3a72c4`, `#37c`, or with opacity `#3a72c480` or `#37c8`. Settings offers opacity for the accent, tint, background, separator and selection colors. Leave a color empty to use the system color. With **Increase Contrast** turned on in System Settings › Accessibility › Display, secondary text and separators move closer to the text color.

## Size and position

In Settings › Appearance › **Window**:

| Setting | Default | Values |
| --- | --- | --- |
| `appearance.layout` | `list` | `list`, or `bar` for one line with the results side by side |
| `appearance.width` | 640 | 420 to 1400 points |
| `appearance.max_rows` | 8 | 3 to 30 |
| `appearance.corner_radius` | 26 | 0 to 40 |
| `appearance.padding` | 16 | 6 to 48 |
| `appearance.shadow` | on | |
| `appearance.position` | `top` | `top`, `center` (the whole list centered), `mouse` |
| `appearance.top` | 0.22 | Distance from the top of the screen, as a fraction |
| `appearance.screen` | `mouse` | `mouse`, `active`, `primary`, `second`, `third` |

A bar shows results as soon as it opens. With `appearance.position` set to `top` and `appearance.top` to 0, it spans the whole width of the screen, as dmenu does.

## Results

In Settings › Appearance › **Results**:

- `appearance.density`: `comfortable`, `compact` or `dense`. Each density has its own row height and icon size (`appearance.row_height.compact`, `appearance.icon_size.compact` and so on).
- `appearance.icons`, `appearance.subtitles`, `appearance.badges` and `appearance.sections` show or hide those parts of each row.
- `appearance.icon_style`: `plain` draws standalone symbols. Choose `tile` to add a tile to custom plugin and user command symbols.
- `appearance.scrollbar`: `overlay`, `always` or `hidden`.
- `appearance.footer` and `appearance.footer_hints` show the footer and its shortcut hints.
- The preview pane: `launcher.preview`, `appearance.preview_position` and `appearance.preview_width`.

## Text

In Settings › Appearance › **Text**: the font (`appearance.font`), monospaced text (`appearance.mono`), match highlighting (`appearance.highlight_matches`), the sizes of the search field, titles, subtitles and section headers, and the search field's placeholder (`launcher.placeholder`).

## Motion

In Settings › Appearance › **Motion**:

- `appearance.motion` scales animation time, from 0 (no animation) to 2.
- `appearance.motion_style`: `fluid`, `snappy` or `subtle`.
- `appearance.animate_results` animates rows as results change.
- `appearance.glide` slides the selection from row to row.

**Overlays** sets how long notices (toasts) stay, where they appear and their text size, and the font, size and timeout of Large Type. Toasts, Large Type, progress, the switcher and the launcher all use the theme's material, colors, font and shadow. When the launcher's footer is hidden, notices appear as toasts and problems show in the search field.

## Make your own theme

Define a theme in `init.lua` with `zwei.theme`. Use full setting names as keys:

```lua
zwei.theme("harbor", {
  ["appearance.material"] = "solid",
  ["appearance.scheme"] = "dark",
  ["appearance.background"] = "#0f1b2a",
  ["appearance.text"] = "#e6edf3",
  ["appearance.text_secondary"] = "#8aa0b4",
  ["appearance.accent"] = "#4fb3d9",
  ["appearance.selection"] = "accent",
})
```

Reload, and `harbor` appears in the theme list with the others. Any setting can be part of a theme, not only colors. Add `title = "Harbor"` to choose the name Settings shows.
