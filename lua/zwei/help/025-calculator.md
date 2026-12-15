---
icon: equal.square
summary: Do math, convert units and currencies in the search field, or work through a problem in a pad.
---
# Calculator

Type a calculation in the launcher and the answer is the first result. Press Return to copy it, or ⌘Return to paste it. Press → for other units, number formats and copy options. Zwei highlights numbers, units, functions and keywords as you type, so you can see how it reads the input.

## Arithmetic

| Type | Answer |
| --- | --- |
| `2 * (3 + 4)` | 14 |
| `2^10` or `2 ** 10` | 1,024 |
| `3(4+1)`, `2pi` | 15, 6.2831853072 |
| `10 mod 3` or `10 % 3` | 1 |
| `5!` | 120 |
| `1e-9`, `1.5 million`, `5k`, `2 dozen` | 1 × 10⁻⁹, 1,500,000, 5,000, 24 |
| `0xff + 1`, `0b1010`, `0o17` | 256, 10, 15 |
| `6 & 3`, `6 \| 3`, `5 xor 3`, `1 << 4`, `~5` | 2, 7, 6, 16, -6 |
| `5 plus 3 times 2`, `10 divided by 4` | 11, 2.5 |
| `5 squared`, `2 to the power of 10` | 25, 1,024 |
| `half of 80`, `½ of 80`, `twice 21` | 40, 40, 42 |
| `1_000 x 3`, `6 × 7`, `√16`, `π` | 3,000, 42, 4, 3.1415926536 |
| `what is 2+2`, `2+2=` | 4 |

A leading `=` opens the Lua console. Put `=` at the end to stay in calculator search.

Answers can be shown another way: `255 in hex`, `255 to binary`, `255 in oct`, `0.75 to fraction`, `0.25 to %`, `1/3 to 3 decimals`, `pi to 4 dp`, `1234567 in sci`.

Both `1,234.5` and `1.234,5` are read as numbers. **Decimal Separator** picks the one answers use.

## Percentages

| Type | Answer |
| --- | --- |
| `15% of 80` | 12 |
| `80 + 15%`, `80 - 15%` | 92, 68 |
| `15% off 80`, `5% on 200` | 68, 210 |
| `20 is what % of 80`, `20 as a percentage of 80` | 25% |
| `30 is 20% of what` | 150 |

## Units

Write a quantity with a unit; add `to` or `in` and a unit to convert it. A quantity on its own shows its common counterpart, so `10 km` answers in miles.

- `1.8 m to ft`, `5 ft 10 in to cm`, `180 cm in ft and in`
- `-40 °C to F`, `98.6 fahrenheit in celsius`, `37c`. Lowercase `f` means feet when converting to a length, as in `10f in m`.
- `60 mph in m/s`, `8 L/100km to mpg`, `1 Gbps to MB/s`, `3 GB in MiB`
- `1 acre in m²`, `1 cup + 2 tbsp in ml`, `10 kg in lb and oz`, `1 bar to psi`
- `90 minutes in hours and minutes`, `100000 s in d h min s`
- `how many feet in a mile`
- `5'10" to cm`, `2 em to px at 18px`

Units combine: `5 km + 300 m`, `100 km / 2 h` (50 km/h), `2 m * 3 m` (6 m²), `120 V * 2 A` (240 W), `1 GB / 10 MB/s` (100 s). Units that don't fit together say so: `5 kg to m` answers "Can't convert kilograms to meters".

## Currencies

`20 usd to eur`, `€15 in gbp`, `$100 in inr`, `10 USD + 5 EUR`. The launcher and pad share ECB reference rates from api.frankfurter.dev. Zwei checks for fresh rates when you convert a currency and the saved rates are over 12 hours old. Adding amounts in the same currency works offline.

The pad shows the rate date below your calculations. If a refresh fails, it keeps using saved rates. Choose **Retry** to check again. Totals use the full precision of each conversion. Turn off **Convert Currencies** (`calc.currency`) to disable currency calculations.

## Functions and constants

`sqrt`, `cbrt` (or `cube root of 27`), `abs`, `round(x, places)`, `floor`, `ceil`, `trunc`, `sign`, `exp`, `ln`, `log` (base 10, or `log(8, 2)`), `log2`, `sin`, `cos`, `tan`, `sec`, `cot`, their inverses and hyperbolic forms, `min`, `max`, `sum`, `product`, `count`, `avg`, `median`, `mode`, `range`, `stdev`, `var`, `hypot`, `gcd`, `lcm`, `fact`, `ncr` (or `5 choose 2`), `npr`, `clamp(x, lo, hi)`, `random`, `randint`.

Angles are radians unless you write degrees: `sin 30°`, `sin(30 deg)`, `asin(0.5) to deg`. Constants: `pi`, `tau`, `phi`, `e`.

## Variables and your own functions

In a pad, assign with `=`: `x = 5`, then `2x + 1` on a later line. Names start with a letter. Define a function with `f(t) = t^2 + 1`, then `f(3)`. `ans` is the last answer. Names belong to the pad they are defined in.

## The pad

Run **Convert Units** for a list of conversions as you type. Run **Calculator** for a pad: a page of text where each line gets its answer on the right as you type.

```
# Costs
Rent: 1200
Food: 300 // weekly
total
average

line2 * 12
```

- `# heading` starts a new block, and so does a blank line.
- `Label:` before an expression and `// comment` after it are ignored.
- `total` (or `sum`) and `average` (or `avg`) add up the answers of the block so far. `prev` is the line above, `line2` is line 2.
- Variables and functions defined in the pad work on the lines below them.
- Lines that aren't math stay as plain text.

Pads are plain text files in Zwei's data folder (`pads/`), saved a second after you stop typing. Press → on **Calculator** to choose, rename or start another pad. Deleting a pad moves it to the Trash. **Open in Calculator** on a launcher answer adds that calculation to the pad.

## Options

| Setting | Key | Default |
| --- | --- | --- |
| Decimal Places | `calc.precision` | 10 |
| Thousands Separators | `calc.grouping` | on |
| Decimal Separator | `calc.decimal` | `dot` (1,234.5); `comma` for 1.234,5 |
| Convert Currencies | `calc.currency` | on |

Query highlighting follows the theme. Set its style with **Query Highlighting** (`appearance.token_style`: `chip`, `color`, `underline` or `off`) and its colors with `appearance.token_number`, `token_unit`, `token_function`, `token_variable`, `token_date` and `token_entity`.

## From Lua

```lua
local r = zwei.calc.eval("1.8 m to ft")           -- r.title, r.plain, r.value, r.unit
local env = { vars = {}, funcs = {} }
zwei.calc.eval("x = 5", { env = env })
zwei.calc.eval("2x", { env = env }).title          -- "10"
local pad = zwei.calc.pad("a = 2\na * 3")          -- pad.lines[2].text == "6"
```
