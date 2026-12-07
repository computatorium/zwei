#!/usr/bin/env python3
"""WCAG contrast for every theme in lua/zwei/options.lua.

Primary and secondary text must reach AA on the surface, primary text also on the
selected row; secondary text on the selected row is reported, and must reach 3:1. Translucent
materials are modelled as a surface mixed with whatever is behind the window; the
backdrop is swept from black to white and the worst case is reported.
Usage: scripts/contrast.py [options.lua] [--all]
"""
import re
import sys

AA = 4.5

# Opaque colours the system draws for each material and scheme, and how much of
# the backdrop shows through (approximations of macOS 26 materials).
MATERIAL = {
    "glass": {"light": ("#f6f6f8", 0.28), "dark": ("#1c1c1e", 0.28)},
    "clear": {"light": ("#f6f6f8", 0.80), "dark": ("#1c1c1e", 0.80)},
    "blur": {"light": ("#ececee", 0.22), "dark": ("#262628", 0.22)},
}
WINDOW = {"light": "#ececec", "dark": "#1e1e1e"}
TEXT = {"light": "#000000d9", "dark": "#ffffffd9"}
DIM = {"light": "#000000b3", "dark": "#ffffffb8"}


def rgba(h):
    h = h.lstrip("#")
    if len(h) == 3:
        h = "".join(c * 2 for c in h)
    a = int(h[6:8], 16) / 255 if len(h) == 8 else 1.0
    return [int(h[i:i + 2], 16) / 255 for i in (0, 2, 4)], a


def over(fg, bg):
    (c, a), b = rgba(fg) if isinstance(fg, str) else fg, bg
    return [a * x + (1 - a) * y for x, y in zip(c, b)]


def lum(c):
    f = lambda v: v / 12.92 if v <= 0.04045 else ((v + 0.055) / 1.055) ** 2.4
    return 0.2126 * f(c[0]) + 0.7152 * f(c[1]) + 0.0722 * f(c[2])


def ratio(a, b):
    x, y = sorted((lum(a), lum(b)), reverse=True)
    return (x + 0.05) / (y + 0.05)


def parse(path):
    src = open(path).read()
    themes = []
    for m in re.finditer(r'theme\("([^"]+)",\s*\{(.*?)\}\)', src, re.S):
        t = {}
        for k, v in re.findall(r'(\w+)\s*=\s*("[^"]*"|[\w.]+)', m.group(2)):
            t[k] = v.strip('"') if v.startswith('"') else (v == "true" if v in ("true", "false") else float(v))
        themes.append((m.group(1), t))
    return themes


def surfaces(t, scheme):
    """Opaque colours behind the text, one per backdrop in the sweep."""
    mat = t.get("material", "glass")
    bg = t.get("background") or WINDOW[scheme]
    if mat == "solid":
        return [over(bg, [1, 1, 1]) if rgba(bg)[1] < 1 else rgba(bg)[0]]
    base, show = MATERIAL[mat][scheme]
    out = []
    for g in range(0, 256, 5):
        back = [g / 255] * 3
        s = over((rgba(base)[0], 1 - show), back)
        tint = t.get("tint")
        if tint:
            s = over(tint, s)
        op = float(t.get("opacity", 0))
        if op > 0:
            s = over((rgba(bg)[0], op * rgba(bg)[1]), s)
        out.append(s)
    return out


def check(t, scheme):
    text = t.get("text") or TEXT[scheme]
    dim = t.get("text_secondary") or DIM[scheme]
    res = {"text": 99, "dim": 99, "sel": 99, "seldim": 99}
    sel = t.get("selection", "subtle")
    for s in surfaces(t, scheme):
        tc, dc = over(text, s), over(dim, s)
        res["text"] = min(res["text"], ratio(tc, s))
        res["dim"] = min(res["dim"], ratio(dc, s))
        if sel == "accent":
            acc = t.get("accent") or "#0a64d6"
            fill = over(acc, s)
            ink = t.get("selection_text") or ("#ffffff" if ratio([1, 1, 1], fill) >= ratio([0, 0, 0], fill) else "#000000d9")
            st, sd = over(ink, fill), over((rgba(ink)[0], rgba(ink)[1] * 0.78), fill)
            res["sel"], res["seldim"] = min(res["sel"], ratio(st, fill)), min(res["seldim"], ratio(sd, fill))
        else:
            c, _ = rgba(text)
            fill = over((c, 0.10 if scheme == "dark" else 0.08), s)
            res["sel"] = min(res["sel"], ratio(over(text, fill), fill))
            res["seldim"] = min(res["seldim"], ratio(over(dim, fill), fill))
    return res


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    path = args[0] if args else __file__.rsplit("/", 2)[0] + "/lua/zwei/options.lua"
    bad = 0
    print(f"{'theme':<16} {'scheme':<6} {'text':>6} {'second':>7} {'sel':>6} {'seldim':>7}")
    for name, t in parse(path):
        schemes = [t["scheme"]] if t.get("scheme") in ("light", "dark") else ["light", "dark"]
        for sc in schemes:
            r = check(t, sc)
            fail = [k for k in ("text", "dim", "sel") if r[k] < AA] + (["seldim"] if r["seldim"] < 3 else [])
            bad += bool(fail)
            mark = "  FAIL " + ",".join(fail) if fail else ""
            if not fail and r["seldim"] < AA:
                mark = "  (secondary on selected row below AA over the worst backdrop)"
            print(f"{name:<16} {sc:<6} {r['text']:6.2f} {r['dim']:7.2f} {r['sel']:6.2f} {r['seldim']:7.2f}{mark}")
    print(f"\n{'all pass' if not bad else f'{bad} failing'} (AA {AA}:1; translucent materials use the worst backdrop)")
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
