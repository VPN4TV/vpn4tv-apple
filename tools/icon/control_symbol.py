#!/usr/bin/env python3
"""VPN4TV logo as a custom SF Symbol for the Control Center control.

Writes WidgetExtension/Assets.xcassets/vpn4tv.logo.symbolset from the
monochrome wordmark of the Mac menu bar (MacLibrary/.../MenuIcon.imageset/
logo.svg): an SF Symbols template 4.0 with the three interpolation sources
(Ultralight-S, Regular-S, Black-S). The wordmark has one weight, so the three
sources carry the same outline and every weight draws it alike. Sized like the
wide system symbols (textformat.abc): the system sets controls' symbols in a
circle. Run from the repo root: python3 tools/icon/control_symbol.py
"""
import json
import os
import re

SOURCE = "MacLibrary/Assets.xcassets/MenuIcon.imageset/logo.svg"
OUT = "WidgetExtension/Assets.xcassets/vpn4tv.logo.symbolset"
NAME = "vpn4tv.logo"

INK_WIDTH = 144.0  # the Small scale; Medium is about 1.27 times as wide
SIDE_BEARING = 6.0
CAP_HEIGHT = 70.459  # the template's cap height at every scale

# Column centres of the template (the Notes' weight labels) and the baselines.
COLUMNS = {"Ultralight": 559.711, "Regular": 1449.84, "Black": 2933.4}
BASELINE_S = 696

H_REFERENCE = (
    "M0.993654 0L3.63775 0L29.3281-67.1323L30.0303-67.1323L30.0303-70.459L28.1226-70.459Z"
    "M11.6885-24.4799L46.9815-24.4799L46.2315-26.7285L12.4385-26.7285Z"
    "M55.1196 0L57.7637 0L30.6382-70.459L29.4326-70.459L29.4326-67.1323Z"
)


def wordmark_path():
    svg = open(SOURCE, encoding="utf-8").read()
    paths = re.findall(r'\sd="([^"]+)"', svg)
    assert len(paths) == 1, "expected the one outline of the wordmark"
    pattern = r"[MLCZ]|-?\d+(?:\.\d+)?"
    # Absolute moves, lines and curves only: anything else would be lost.
    assert re.sub(pattern, "", paths[0]).strip(" ,") == "", "unexpected path commands"
    return re.findall(pattern, paths[0])


def transform(tokens):
    numbers = [float(t) for t in tokens if t not in "MLCZ"]
    xs, ys = numbers[0::2], numbers[1::2]
    x0, x1, y0, y1 = min(xs), max(xs), min(ys), max(ys)
    k = INK_WIDTH / (x1 - x0)
    height = (y1 - y0) * k
    top = -(CAP_HEIGHT + height) / 2  # centred on the middle of the cap height
    out, pair = [], []
    for t in tokens:
        if t in "MLCZ":
            out.append(t)
            continue
        pair.append(float(t))
        if len(pair) == 2:
            x = SIDE_BEARING + (pair[0] - x0) * k
            y = top + (pair[1] - y0) * k
            out.append(f"{x:.4f} {y:.4f}".replace(".0000", ""))
            pair = []
    return " ".join(out), INK_WIDTH + 2 * SIDE_BEARING


def template(d, advance):
    lines = []
    for scale, baseline in (("S", 696), ("M", 1126), ("L", 1556)):
        lines.append(f'  <g id="H-reference" style="fill:#27AAE1;stroke:none;" transform="matrix(1 0 0 1 339 {baseline})">\n   <path d="{H_REFERENCE}"/>\n  </g>')
        lines.append(f'  <line id="Baseline-{scale}" style="fill:none;stroke:#27AAE1;opacity:1;stroke-width:0.5;" x1="263" x2="3036" y1="{baseline}" y2="{baseline}"/>')
        lines.append(f'  <line id="Capline-{scale}" style="fill:none;stroke:#27AAE1;opacity:1;stroke-width:0.5;" x1="263" x2="3036" y1="{baseline - CAP_HEIGHT:.3f}" y2="{baseline - CAP_HEIGHT:.3f}"/>')
    symbols = []
    for weight in ("Ultralight", "Regular", "Black"):
        left = COLUMNS[weight] - advance / 2
        for side, x in (("left", left), ("right", left + advance)):
            lines.append(f'  <line id="{side}-margin-{weight}-S" style="fill:none;stroke:#00AEEF;stroke-width:0.5;opacity:1.0;" x1="{x:.3f}" x2="{x:.3f}" y1="600.785" y2="720.121"/>')
        symbols.append(f'  <g id="{weight}-S" transform="matrix(1 0 0 1 {left:.3f} {BASELINE_S})">\n   <path class="monochrome-0 multicolor-0:tintColor hierarchical-0:primary" d="{d}"/>\n  </g>')
    labels = "".join(
        f'  <text style="stroke:none;fill:black;font-family:sans-serif;font-size:13;text-anchor:middle;" transform="matrix(1 0 0 1 {x} 322)">{w}</text>\n'
        for w, x in (("Ultralight", 559.711), ("Thin", 856.422), ("Light", 1153.13), ("Regular", 1449.84), ("Medium", 1746.56),
                     ("Semibold", 2043.27), ("Bold", 2339.98), ("Heavy", 2636.69), ("Black", 2933.4)))
    return f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE svg
PUBLIC "-//W3C//DTD SVG 1.1//EN"
       "http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd">
<svg version="1.1" xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="3300" height="2200">
 <style>.monochrome-0 {{fill:#000000}}

.multicolor-0:tintColor {{fill:#007AFF}}

.hierarchical-0:primary {{fill:#212121}}
</style>
 <g id="Notes">
  <rect height="2200" id="artboard" style="fill:white;opacity:1" width="3300" x="0" y="0"/>
  <line style="fill:none;stroke:black;opacity:1;stroke-width:0.5;" x1="263" x2="3036" y1="292" y2="292"/>
  <text style="stroke:none;fill:black;font-family:sans-serif;font-size:13;font-weight:bold;" transform="matrix(1 0 0 1 263 322)">Weight/Scale Variations</text>
{labels}  <line style="fill:none;stroke:black;opacity:1;stroke-width:0.5;" x1="263" x2="3036" y1="1903" y2="1903"/>
  <text id="template-version" style="stroke:none;fill:black;font-family:sans-serif;font-size:13;text-anchor:end;" transform="matrix(1 0 0 1 3036 1933)">Template v.4.0</text>
  <text style="stroke:none;fill:black;font-family:sans-serif;font-size:13;text-anchor:end;" transform="matrix(1 0 0 1 3036 1951)">Requires Xcode 14 or greater</text>
  <text id="descriptive-name" style="stroke:none;fill:black;font-family:sans-serif;font-size:13;text-anchor:end;" transform="matrix(1 0 0 1 3036 1969)">Generated from {NAME}</text>
  <text style="stroke:none;fill:black;font-family:sans-serif;font-size:13;text-anchor:end;" transform="matrix(1 0 0 1 3036 1987)">Typeset at 100 points</text>
  <text style="stroke:none;fill:black;font-family:sans-serif;font-size:13;" transform="matrix(1 0 0 1 263 726)">Small</text>
  <text style="stroke:none;fill:black;font-family:sans-serif;font-size:13;" transform="matrix(1 0 0 1 263 1156)">Medium</text>
  <text style="stroke:none;fill:black;font-family:sans-serif;font-size:13;" transform="matrix(1 0 0 1 263 1586)">Large</text>
 </g>
 <g id="Guides">
{chr(10).join(lines)}
 </g>
 <g id="Symbols">
{chr(10).join(symbols)}
 </g>
</svg>
"""


def main():
    d, advance = transform(wordmark_path())
    os.makedirs(OUT, exist_ok=True)
    with open(os.path.join(OUT, NAME + ".svg"), "w", encoding="utf-8") as f:
        f.write(template(d, advance))
    contents = {
        "info": {"author": "xcode", "version": 1},
        "symbols": [{"filename": NAME + ".svg", "idiom": "universal"}],
    }
    with open(os.path.join(OUT, "Contents.json"), "w", encoding="utf-8") as f:
        f.write(json.dumps(contents, indent=2, separators=(",", " : ")) + "\n")


if __name__ == "__main__":
    main()
