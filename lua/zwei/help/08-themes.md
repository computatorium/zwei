---
icon: paintpalette
summary: Pick a theme, change colors, size, position, fonts and motion, or make your own theme.
---
# Themes and Appearance

The launcher uses Liquid Glass by default. A theme changes its material and colors in one step; every part of a theme can then be adjusted on its own.

## Choose a theme

Run **Themes** and move with ↑ and ↓ or type part of a name. The launcher previews the highlighted theme with your existing overrides. Return saves it. Escape restores the previous look.

Use **Customize Launcher** to preview a layout, density, width, installed font, color or shortcut style. In a color picker, choose a swatch or type a hex value such as `#2969FF` or `#2969FF80`. Open Actions on a setting to reset it to its inherited value.

You can also choose a theme in Settings › Appearance › Theme or from Terminal.

```sh
zwei theme              # list themes, ● marks the current one
zwei theme nord
```

Zwei comes with these themes:

| Kind | Themes |
| --- | --- |
| Adaptive palettes | `fjord` (blue glass), `grove` (forest green), `iris` (violet blur), `clay` (warm serif), `slate` (dense monospace), `orchard` (berry and rose) |
| Glass and blur | `glass` (the default), `clear`, `tinted`, `frost`, `aqua`, `spotlight`, `mono`, `aurora` (violet clear glass), `popover` (a small menu at the pointer), `hud` (a dense dark blur), `zen` (text only, centered) |
| Solid | `graphite`, `paper`, `ink`, `newsprint` (serif, inverted selection), `phosphor` (green terminal), `high_contrast` |
| Editor palettes | `catppuccin_latte`, `catppuccin_frappe`, `catppuccin_macchiato`, `catppuccin_mocha`, `nord`, `dracula`, `solarized_light`, `solarized_dark`, `gruvbox_light`, `gruvbox_dark`, `tokyo_day`, `tokyo_night`, `rose_pine_dawn`, `rose_pine`, `one_light`, `one_dark`, `github_light`, `github_dark`, `everforest_light`, `everforest`, `kanagawa_lotus`, `kanagawa` |
| Top edge | `island` (grows out of the notch), `wings` (beside the notch), `menu_bar` (in the menu bar) |
| Classic | `rofi` (a centered list), `dmenu` (a bar across the top of the screen) |

Glass themes follow the macOS appearance unless they set a scheme. Editor palettes are solid, so their colors look as they do in the editor.

In Settings, filter the cards by appearance or open the menu next to the filters to jump to a theme by name. The filters describe the original presets. The cards include your overrides. Choose **Adaptive** for themes that follow the Mac's light and dark modes. To keep one version of an adaptive theme, set **Color Scheme** to **Light** or **Dark**.

The theme applies to everything Zwei draws over the desktop: the launcher, the switcher, previews, toasts, Large Type and progress panels. They share its material, colors, fonts, row height, icon size and selection style.

A setting you change yourself always wins over the theme. To go back to the theme's value, right-click the setting and choose **Reset to Default**.

## Colors and material

In Settings › Appearance › **Theme**:

| Setting | Values |
| --- | --- |
| `appearance.scheme` | `auto` (follow macOS), `light`, `dark` |
| `appearance.palette` | `system`, `fjord`, `grove`, `iris`, `clay`, `slate`, `orchard`. Supplies the background, text, secondary text, separator and accent wherever the individual color is empty. |
| `appearance.material` | `glass`, `clear`, `blur`, `solid` |
| `appearance.opacity` | Background opacity, 0 to 1 |
| `appearance.accent`, `appearance.tint`, `appearance.background` | Colors |
| `appearance.text`, `appearance.text_secondary`, `appearance.separator` | Colors |
| `appearance.selection` | `subtle` (neutral), `tinted` (a soft accent wash with a thin edge), `accent` (solid), `outline` |
| `appearance.selection_color` | The color for tinted, solid and outline selections. Uses the accent color if empty. |
| `appearance.selection_text` | Text on an `accent` selection; black or white, whichever reads better, if empty |

Colors are hex: `#3a72c4`, `#37c`, or with opacity `#3a72c480` or `#37c8`. Settings offers opacity for the accent, tint, background, separator and selection colors. Leave a color empty to use the system color. With **Increase Contrast** turned on in System Settings › Accessibility › Display, secondary text and separators move closer to the text color.

## Size and position

In Settings › Appearance › **Window**:

| Setting | Default | Values |
| --- | --- | --- |
| `appearance.layout` | `list` | `list`; `bar` for one line with the results side by side; `menubar`, `island` or `wings` (see below) |
| `appearance.width` | 640 | 420 to 1400 points |
| `appearance.max_rows` | 8 | 3 to 30 |
| `appearance.corner_radius` | 26 | 0 to 40 |
| `appearance.padding` | 16 | 6 to 48 |
| `appearance.shadow` | on | |
| `appearance.position` | `top` | `top`, `center` (the whole list centered), `mouse` |
| `appearance.top` | 0.22 | Distance from the top of the screen, as a fraction |
| `appearance.screen` | `mouse` | `mouse`, `active`, `primary`, `second`, `third` |

A bar shows results as soon as it opens. With `appearance.position` set to `top` and `appearance.top` to 0, it spans the whole width of the screen, as dmenu does.

## At the top edge

Three layouts use the menu bar and the notch. Each one reads the notch and the menu bar height from the display the launcher opens on, so a display without a notch, such as an external display, gets its own version.

| Layout | With a notch | Without a notch |
| --- | --- | --- |
| `menubar` | Covers the menu bar. The query is left of the notch; results run to the right and continue past the notch. ←/→ move, Return runs. | One strip across the menu bar |
| `island` | Grows down out of the notch and retracts into it, leaving the menu bar beside it uncovered. Everything works here, previews included. | Hangs from the menu bar at the top center |
| `wings` | The query on the left of the notch, the top result or answer on the right. ↓ drops the list from under the notch. | One centered line |

These layouts turn the launcher black; toasts and the switcher keep the theme. On OLED and mini-LED displays the black joins the notch without a seam. Below the menu bar a thin edge keeps them visible on other displays. They keep the theme's font, accent and selection; colors that would not read on black use the system colors. Views that need room, such as forms and games, open as a normal panel in `menubar` and `wings`. With **Reduce Motion** on, they fade in and out instead of growing.

They sit above the menu bar and above menu bar managers such as Ice and Bartender, and take the clicks in the strip while open. A manager set to show its items on hover can still open them under Zwei, because it watches the pointer rather than the windows; turn off Show on Hover in Ice (Settings › General) or the hover trigger in Bartender. Zwei says this once when it finds one running.

## Results

In Settings › Appearance › **Results**:

- `appearance.density`: `comfortable`, `compact` or `dense`. Each density has its own row height and icon size (`appearance.row_height.compact`, `appearance.icon_size.compact` and so on).
- `appearance.icons`, `appearance.subtitles`, `appearance.aliases`, `appearance.badges` and `appearance.shortcuts` control what each result shows. Hiding aliases or shortcuts keeps them available from the keyboard.
- **File Breadcrumbs** (`appearance.file_breadcrumbs`) shows parent folders for matching names in `automatic` mode. Choose `always` for a path on every file row or `never` to turn it off. The rofi preset uses `always` and shows a shortcut footer below the list.
- `appearance.shortcut_style` shows each shortcut as one keycap (`grouped`), separate keys (`individual`) or text (`plain`). Separate keys regroup when space is tight.
- `appearance.row_separators` draws a line between results in each group. Choose `inset` to line it up with titles, `full` for the full row, or `none` to hide it.
- `appearance.sections` groups results under headings. `appearance.section_icons` adds symbols to familiar groups like Favorites and Recent Searches.
- `appearance.subtitle_position` places the subtitle alongside the title (`inline`) or on a second line (`stacked`). List rows grow to fit the text. Single-line bars stay inline.
- `appearance.icon_style`: `plain` draws standalone symbols. Choose `tile` to add a tile to custom plugin and user command symbols.
- `appearance.scrollbar`: `overlay`, `always` or `hidden`.
- `appearance.footer` and `appearance.footer_hints` show the footer and its shortcut hints. Click an action in the footer or press its keys.
- `appearance.result_count` displays the total number of matches when the footer has room. Notices and problems take priority.
- `launcher.preview` sets when previews appear. Use ⇧⌘I (`keys.preview`) to toggle the pane. Set its side and size with `appearance.preview_position` and `appearance.preview_width`.

## Text

In Settings › Appearance › **Text**: the font (`appearance.font`), monospaced text (`appearance.mono`), match highlighting (`appearance.highlight_matches`), the sizes of the search field, titles, subtitles and section headers, and the search field's placeholder (`launcher.placeholder`).

Choose `bold`, `underline` or `color` for `appearance.match_style`. Color uses the accent on matching letters and falls back to bold when contrast is low.

## Motion

In Settings › Appearance › **Motion**:

- `appearance.motion` scales animation time, from 0 (no animation) to 2.
- `appearance.motion_style` offers `fluid`, `snappy`, `subtle` or `fade`. **Fade Only** keeps opacity changes and turns off movement, as does the Mac’s Reduce Motion setting.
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
