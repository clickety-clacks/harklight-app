#!/usr/bin/env python3
"""Check the message type tints in Design/tokens.json.

Per mode: every pair of the five type tints, and each tint against the
mode's background, panel and chat background, differ by OKLab deltaE >= 0.02; text, secondary and the
type's own color each reach 4.5:1 contrast on every tint.
"""
import itertools
import json
import math
import sys
from pathlib import Path

TOKENS = Path(__file__).resolve().parent.parent / "Design" / "tokens.json"
TYPE_COLORS = {"request": "violet", "info": "sky", "done": "teal", "warning": "amber", "error": "coral"}
MIN_DELTA_E = 0.02
MIN_CONTRAST = 4.5


def rgb(token):
    value = token.lstrip("#")
    if len(value) != 6:
        raise ValueError(f"expected #RRGGBB, got {token}")
    return [int(value[i:i + 2], 16) / 255 for i in (0, 2, 4)]


def linear(channel):
    return channel / 12.92 if channel <= 0.04045 else ((channel + 0.055) / 1.055) ** 2.4


def luminance(color):
    r, g, b = map(linear, color)
    return 0.2126 * r + 0.7152 * g + 0.0722 * b


def contrast(a, b):
    high, low = sorted((luminance(a), luminance(b)), reverse=True)
    return (high + 0.05) / (low + 0.05)


def oklab(color):
    r, g, b = map(linear, color)
    l = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b
    m = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b
    s = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b
    l, m, s = (math.copysign(abs(v) ** (1 / 3), v) for v in (l, m, s))
    return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
            1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
            0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)


def delta_e(a, b):
    return math.dist(oklab(a), oklab(b))


def main():
    tokens = json.loads(TOKENS.read_text())
    failures = []
    for mode in ("dark", "light"):
        colors = tokens[mode]["color"]
        tints = tokens[mode]["derived"]["typeTint"]
        missing = set(TYPE_COLORS) - set(tints)
        if missing:
            failures.append(f"{mode}: missing type tints {sorted(missing)}")
            continue
        surfaces = {role: rgb(colors[role]) for role in ("background", "panel", "chatBackground")}
        for (name_a, a), (name_b, b) in itertools.combinations(sorted(tints.items()), 2):
            distance = delta_e(rgb(a), rgb(b))
            if distance < MIN_DELTA_E:
                failures.append(f"{mode}: {name_a} {a} and {name_b} {b} differ by deltaE {distance:.4f}")
        for name, tint in sorted(tints.items()):
            for surface, color in surfaces.items():
                distance = delta_e(rgb(tint), color)
                if distance < MIN_DELTA_E:
                    failures.append(f"{mode}: {name} {tint} and {surface} differ by deltaE {distance:.4f}")
            for role in ("text", "secondary", TYPE_COLORS[name]):
                ratio = contrast(rgb(colors[role]), rgb(tint))
                if ratio < MIN_CONTRAST:
                    failures.append(f"{mode}: {role} on {name} {tint} is {ratio:.2f}:1")
    if failures:
        print("Type tint check failed:", *failures, sep="\n  ")
        return 1
    print("Type tint check passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
