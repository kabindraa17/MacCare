#!/usr/bin/env python3
"""Generates MacCare's Lottie animations.

Every animation is drawn here from simple shapes, so the JSON files in
MacCare/Resources/Animations are build output: change this script and run it again
instead of editing them.

    python3 Tools/Animations/generate_animations.py

Each animation is 200 x 200 points at 60 frames per second. Feature animations sit on a
colored badge with a white glyph, so they read the same in light and dark mode.
"""

import json
import math
import os
import sys

FPS = 60
SIZE = 200
CENTER = (100, 100)
OUTPUT = os.path.join(os.path.dirname(__file__), "..", "..", "MacCare", "Resources", "Animations")

# macOS system colors, as 0–1 RGB.
BLUE = (0.04, 0.52, 1.0)
GREEN = (0.20, 0.78, 0.35)
ORANGE = (1.0, 0.58, 0.0)
PURPLE = (0.69, 0.32, 0.87)
PINK = (1.0, 0.18, 0.33)
TEAL = (0.19, 0.69, 0.78)
INDIGO = (0.35, 0.34, 0.84)
RED = (1.0, 0.23, 0.19)
YELLOW = (1.0, 0.75, 0.0)
GRAY = (0.56, 0.56, 0.58)
MINT = (0.0, 0.70, 0.66)
BROWN = (0.64, 0.52, 0.37)
CYAN = (0.20, 0.68, 0.90)
WHITE = (1.0, 1.0, 1.0)


# MARK: - Values

EASE = ({"x": [0.42], "y": [0]}, {"x": [0.58], "y": [1]})
LINEAR = ({"x": [0], "y": [0]}, {"x": [1], "y": [1]})
EASE_OUT = ({"x": [0.2], "y": [0]}, {"x": [0.3], "y": [1]})


def _list(value):
    return list(value) if isinstance(value, (list, tuple)) else [value]


def keys(*frames, ease=EASE):
    """An animated value from (frame, value) pairs. A pair can carry its own easing as a third item."""
    out = []
    for index, frame in enumerate(frames):
        time, value = frame[0], frame[1]
        keyframe = {"t": time, "s": _list(value)}
        if index < len(frames) - 1:
            curve = frame[2] if len(frame) > 2 else ease
            keyframe["o"], keyframe["i"] = curve
        out.append(keyframe)
    return {"a": 1, "k": out}


def value(v):
    """Wraps a plain value as a static Lottie property; passes animated ones through."""
    if isinstance(v, dict) and "a" in v:
        return v
    return {"a": 0, "k": list(v) if isinstance(v, tuple) else v}


def color(rgb):
    return list(rgb) + [1]


# MARK: - Shapes

def stacked(items):
    """Lottie draws the first item on top. Items here are written bottom to top, so groups are
    reversed. Plain shapes and their fills stay together, wrapped in a group of their own when
    they sit beside other groups."""
    items = list(items)
    if all(item["ty"] != "gr" for item in items):
        return items
    groups, run = [], []
    for item in items:
        if item["ty"] == "gr":
            if run:
                groups.append(_wrap(run))
                run = []
            groups.append(item)
        else:
            run.append(item)
    if run:
        groups.append(_wrap(run))
    return list(reversed(groups))


def _wrap(items):
    return {"ty": "gr", "nm": "Shapes", "it": items + [_transform((0, 0), (0, 0), (100, 100), 0, 100)]}


def _transform(p, a, s, r, o):
    return {
        "ty": "tr", "p": value(p), "a": value(a), "s": value(s), "r": value(r), "o": value(o),
        "sk": value(0), "sa": value(0), "nm": "Transform",
    }


def group(*items, p=(0, 0), a=(0, 0), s=(100, 100), r=0, o=100, name="Group"):
    # Modifiers such as trim apply to the shapes before them, so a group of shapes keeps its order.
    return {"ty": "gr", "nm": name, "it": stacked(items) + [_transform(p, a, s, r, o)]}


def rect(w, h, x=0, y=0, radius=0):
    return {"ty": "rc", "d": 1, "s": value((w, h)), "p": value((x, y)), "r": value(radius), "nm": "Rect"}


def ellipse(w, h=None, x=0, y=0):
    h = w if h is None else h
    return {"ty": "el", "d": 1, "s": value((w, h)), "p": value((x, y)), "nm": "Ellipse"}


def path(points, closed=True, tangents=None):
    """A path through `points`. `tangents` holds (in, out) offsets per point for curves."""
    tangents = tangents or [((0, 0), (0, 0))] * len(points)
    shape = {
        "c": closed,
        "v": [list(p) for p in points],
        "i": [list(t[0]) for t in tangents],
        "o": [list(t[1]) for t in tangents],
    }
    return {"ty": "sh", "d": 1, "ks": {"a": 0, "k": shape}, "nm": "Path"}


def arc(radius, start, end, cx=0, cy=0):
    """An open path along a circle, in degrees clockwise from 3 o'clock."""
    segments = max(1, math.ceil(abs(end - start) / 90))
    step = (end - start) / segments
    handle = 4 / 3 * math.tan(math.radians(step) / 4) * radius
    points, tangents = [], []
    for index in range(segments + 1):
        angle = math.radians(start + step * index)
        x, y = cx + radius * math.cos(angle), cy + radius * math.sin(angle)
        dx, dy = -math.sin(angle) * handle, math.cos(angle) * handle
        points.append((x, y))
        tangents.append(((-dx, -dy) if index > 0 else (0, 0), (dx, dy) if index < segments else (0, 0)))
    return path(points, closed=False, tangents=tangents)


def star(radius, inner=0.3):
    """A four-pointed sparkle."""
    r = radius * inner
    return path([(0, -radius), (r, -r), (radius, 0), (r, r), (0, radius), (-r, r), (-radius, 0), (-r, -r)])


def polygon(points):
    return path(points)


def gear(outer, inner, teeth):
    points = []
    for index in range(teeth):
        base = 360 / teeth * index
        for offset, radius in ((-11, inner), (-6, outer), (6, outer), (11, inner)):
            angle = math.radians(base + offset)
            points.append((radius * math.cos(angle), radius * math.sin(angle)))
    return path(points)


def fill(rgb, o=100):
    return {"ty": "fl", "c": value(color(rgb)), "o": value(o), "r": 1, "nm": "Fill"}


def stroke(rgb, width, o=100, cap=2):
    return {"ty": "st", "c": value(color(rgb)), "o": value(o), "w": value(width), "lc": cap, "lj": 2, "ml": 4, "nm": "Stroke"}


def trim(start=0, end=100, offset=0):
    return {"ty": "tm", "s": value(start), "e": value(end), "o": value(offset), "m": 1, "nm": "Trim"}


# MARK: - Layers and files

class Animation:
    def __init__(self, name, frames):
        self.name = name
        self.frames = frames
        self.layers = []  # Bottom to top.

    def layer(self, *shapes, name="Layer", p=CENTER, s=(100, 100), r=0, o=100):
        self.layers.append({
            "ddd": 0, "ty": 4, "nm": name, "sr": 1, "ao": 0, "bm": 0,
            "ks": {"o": value(o), "r": value(r), "p": value(p + (0,) if len(p) == 2 else p), "a": value((0, 0, 0)), "s": value(s + (100,) if len(s) == 2 else s)},
            "shapes": stacked(shapes), "ip": 0, "op": self.frames, "st": 0,
        })
        return self

    def json(self):
        layers = []
        for index, layer in enumerate(reversed(self.layers), start=1):
            layers.append(dict(layer, ind=index))
        return {
            "v": "5.7.4", "fr": FPS, "ip": 0, "op": self.frames, "w": SIZE, "h": SIZE,
            "nm": self.name, "ddd": 0, "assets": [], "layers": layers,
        }


def badge(name, tint, frames=120):
    """A new animation with a colored badge and a soft ring that pulses outwards."""
    animation = Animation(name, frames)
    pulse = group(
        ellipse(132), stroke(tint, 3),
        s=keys((0, (100, 100)), (frames * 3 // 4, (138, 138)), ease=EASE_OUT),
        o=keys((0, 55), (frames * 3 // 4, 0), ease=EASE_OUT),
    )
    animation.layer(pulse, name="Pulse")
    animation.layer(group(ellipse(132), fill(tint)), name="Badge")
    animation.layer(group(ellipse(118, 118, 0, -4), fill(WHITE, 10)), name="Shine")
    return animation


def swing(frames, low, high):
    """A value that eases low → high → low over the loop."""
    return keys((0, low), (frames // 2, high), (frames, low))


# MARK: - Feature animations

def dashboard():
    a = badge("Dashboard", BLUE)
    needle = group(
        group(rect(5, 30, 0, -13, 2.5), fill(WHITE)),
        group(ellipse(13), fill(WHITE)),
        r=swing(120, -70, 60),
    )
    a.layer(
        group(arc(32, 135, 405), stroke(WHITE, 8, 35)),
        group(arc(32, 135, 405), stroke(WHITE, 8), trim(0, swing(120, 8, 88))),
        needle, p=(100, 106), name="Gauge",
    )
    return a


def smart_care():
    a = badge("Smart Care", PURPLE)
    wand = group(
        group(rect(9, 58, 0, 0, 4.5), fill(WHITE)),
        group(rect(9, 14, 0, -22, 4.5), fill(PURPLE, 45)),
        r=keys((0, 40), (60, 52), (120, 40)), p=(-6, 8),
    )
    sparkles = [
        group(star(13), fill(WHITE), p=(22, -24), s=keys((0, (0, 0)), (20, (110, 110)), (40, (100, 100)), (70, (0, 0)), (120, (0, 0)))),
        group(star(9), fill(WHITE), p=(30, 6), s=keys((0, (0, 0)), (30, (0, 0)), (50, (110, 110)), (70, (100, 100)), (100, (0, 0)), (120, (0, 0)))),
        group(star(7), fill(WHITE), p=(4, -34), s=keys((0, (60, 60)), (60, (0, 0)), (80, (0, 0)), (100, (110, 110)), (120, (60, 60)))),
    ]
    a.layer(wand, *sparkles, name="Wand")
    return a


def storage_analyzer():
    a = badge("Storage Analyzer", INDIGO)
    segments = [(0, 44, 100), (47, 72, 72), (75, 97, 48)]
    rings = []
    for index, (start, end, opacity) in enumerate(segments):
        delay = index * 12
        rings.append(group(
            ellipse(62), stroke(WHITE, 15, opacity, cap=1),
            trim(start, keys((0, start), (delay, start), (delay + 36, end), (96, end), (118, start))),
        ))
    a.layer(group(*rings, r=keys((0, -90), (120, 0))), name="Chart")
    return a


def smart_junk():
    a = badge("Smart Junk Cleaner", TEAL)
    a.layer(
        group(star(30, 0.28), fill(WHITE), p=(-8, 6), r=keys((0, 0), (60, 12), (120, 0)),
              s=keys((0, (100, 100)), (30, (88, 88)), (60, (100, 100)), (90, (92, 92)), (120, (100, 100)))),
        group(star(14), fill(WHITE), p=(22, -22), s=keys((0, (100, 100)), (20, (40, 40)), (40, (110, 110)), (60, (100, 100)), (120, (100, 100)))),
        group(star(10), fill(WHITE), p=(24, 22), s=keys((0, (100, 100)), (60, (100, 100)), (80, (40, 40)), (100, (110, 110)), (120, (100, 100)))),
        name="Sparkles",
    )
    return a


def document(tint, w=38, h=48, lines=3):
    items = [group(rect(w, h, 0, 0, 6), fill(WHITE))]
    for index in range(lines):
        width = w - 16 if index < lines - 1 else (w - 16) * 0.6
        items.append(group(rect(width, 4, -(w - 16 - width) / 2, -h / 2 + 14 + index * 9, 2), fill(tint, 55)))
    return items


def duplicates():
    a = badge("Duplicate Finder", ORANGE)
    back = group(*document(ORANGE), o=60, p=(-9, -9))
    front = group(*document(ORANGE), p=keys((0, (-9, -9)), (36, (9, 9)), (84, (9, 9)), (120, (-9, -9))))
    a.layer(back, front, name="Documents")
    return a


def photo(tint, w=50, h=40):
    return [
        group(rect(w, h, 0, 0, 6), fill(WHITE)),
        group(polygon([(-w / 2 + 6, h / 2 - 6), (-6, -4), (4, 6), (10, 0), (w / 2 - 6, h / 2 - 6)]), fill(tint, 70)),
        group(ellipse(9), fill(tint, 70), p=(w / 2 - 13, -h / 2 + 12),
              s=keys((0, (100, 100)), (60, (125, 125)), (120, (100, 100)))),
    ]


def similar_photos():
    a = badge("Similar Photos", PINK)
    back = group(*photo(PINK), o=65, p=(-8, -6), r=swing(120, -8, -18))
    front = group(*photo(PINK), p=(8, 8), r=swing(120, 4, 10))
    a.layer(back, front, name="Photos")
    return a


def large_old_files():
    a = badge("Large & Old Files", BROWN)
    clock = group(
        group(ellipse(30), fill(WHITE)),
        group(ellipse(30), stroke(BROWN, 3)),
        group(rect(3, 10, 0, -4, 1.5), fill(BROWN), r=keys((0, 0), (120, 360), ease=LINEAR)),
        group(rect(3, 7, 0, -3, 1.5), fill(BROWN), r=keys((0, 90), (120, 120), ease=LINEAR)),
        p=(16, 16),
    )
    a.layer(group(*document(BROWN, 40, 52), p=(-6, -6)), clock, name="File")
    return a


def cloud_shape(tint):
    return group(
        ellipse(36, 36, -14, 2), ellipse(44, 44, 6, -6), ellipse(30, 30, 22, 6), rect(56, 24, 2, 10, 12),
        fill(tint),
    )


def downloads():
    a = badge("Downloads", GREEN)
    tray = group(
        path([(-26, 6), (-26, 24), (26, 24), (26, 6)], closed=False), stroke(WHITE, 7),
    )
    arrow = group(
        group(rect(8, 24, 0, -10, 3), fill(WHITE)),
        group(polygon([(-14, 0), (14, 0), (0, 14)]), fill(WHITE)),
        p=keys((0, (0, -26)), (60, (0, -2)), (120, (0, -2))),
        o=keys((0, 0), (15, 100), (50, 100), (65, 0), (120, 0)),
    )
    a.layer(tray, arrow, name="Tray")
    return a


def cloud_downloads():
    a = badge("iCloud Downloads", CYAN)
    arrow = group(
        group(rect(6, 18, 0, -6, 3), fill(CYAN)),
        group(polygon([(-10, 0), (10, 0), (0, 11)]), fill(CYAN)),
        p=keys((0, (2, -12)), (60, (2, 8)), (120, (2, 8))),
        o=keys((0, 0), (15, 100), (50, 100), (65, 0), (120, 0)),
    )
    a.layer(cloud_shape(WHITE), arrow, name="Cloud")
    return a


def developer_cleanup():
    a = badge("Developer Cleanup", GRAY)
    hammer = group(
        group(rect(8, 44, 0, 0, 4), fill(WHITE)),
        group(rect(34, 14, -4, -22, 4), fill(WHITE)),
        p=(4, 20), a=(0, 20),
        r=keys((0, 35), (40, 35), (52, -10, EASE_OUT), (60, -6), (120, 35)),
    )
    sparks = group(
        group(path([(0, 0), (-8, -4)], closed=False), stroke(WHITE, 3)),
        group(path([(0, 0), (-9, 4)], closed=False), stroke(WHITE, 3)),
        group(path([(0, 0), (-4, 9)], closed=False), stroke(WHITE, 3)),
        p=(-26, -20), o=keys((0, 0), (50, 0), (54, 100), (70, 0), (120, 0)),
    )
    a.layer(hammer, sparks, name="Hammer")
    return a


def folder(tint, opens=True, frames=120):
    back = group(polygon([(-32, -22), (-10, -22), (-4, -16), (32, -16), (32, 24), (-32, 24)]), fill(WHITE, 70))
    page = group(rect(44, 34, 0, 0, 4), fill(WHITE), group(rect(26, 4, 0, -6, 2), fill(tint, 55)),
                 p=keys((0, (0, 8)), (40, (0, -6)), (80, (0, -6)), (frames, (0, 8))) if opens else (0, 2))
    # Scales from its bottom edge, so it tips forward like an opening folder.
    front = group(rect(64, 34, 0, 0, 6), fill(WHITE), p=(0, 25), a=(0, 17),
                  s=keys((0, (100, 100)), (40, (100, 78)), (80, (100, 78)), (frames, (100, 100))) if opens else (100, 100))
    return group(back, page, front, p=(0, -4))


def file_browser():
    a = badge("File Browser", BLUE)
    a.layer(folder(BLUE), name="Folder")
    return a


def applications():
    a = badge("Applications", INDIGO)
    tiles = []
    for index, (x, y) in enumerate([(-15, -15), (15, -15), (-15, 15), (15, 15)]):
        start = index * 15
        tiles.append(group(rect(24, 24, 0, 0, 6), fill(WHITE), p=(x, y),
                           s=keys((0, (100, 100)), (start, (100, 100)), (start + 12, (118, 118)), (start + 26, (100, 100)), (120, (100, 100)))))
    a.layer(*tiles, name="Grid")
    return a


def cleanup_history():
    a = badge("Cleanup History", MINT)
    circle = group(
        group(arc(30, 200, 470), stroke(WHITE, 6)),
        group(polygon([(0, -9), (11, 2), (-6, 6)]), fill(WHITE), p=(-28, -11), r=-20),
        r=keys((0, 0), (120, -360), ease=LINEAR),
    )
    hands = group(
        group(rect(5, 16, 0, -6, 2.5), fill(WHITE)),
        group(rect(5, 12, 4, 2, 2.5), fill(WHITE), r=-60),
    )
    a.layer(circle, hands, name="History")
    return a


def trash_can(tint, lid_rotation=0, lid_lift=(0, 0)):
    body = group(polygon([(-24, -16), (24, -16), (19, 30), (-19, 30)]), fill(WHITE))
    stripes = [group(rect(4, 28, x, 7, 2), fill(tint, 60)) for x in (-9, 0, 9)]
    lid = group(
        group(rect(58, 8, 0, 0, 4), fill(WHITE)),
        group(rect(18, 8, 0, -6, 3), fill(WHITE)),
        p=lid_lift, a=(27, 0), r=lid_rotation,
    )
    return [body, *stripes, group(lid, p=(27, -21))]


def trash():
    a = badge("Trash", GRAY)
    a.layer(*trash_can(GRAY,
                       lid_rotation=keys((0, 0), (20, -28), (40, -28), (54, 4, EASE_OUT), (62, 0), (120, 0)),
                       lid_lift=keys((0, (0, 0)), (20, (0, -8)), (40, (0, -8)), (54, (0, 0)), (120, (0, 0)))),
            p=(100, 104), name="Can")
    return a


def diagnostics():
    a = badge("System Diagnostics", RED)
    beat = [(-38, 4), (-16, 4), (-9, -12), (-1, 22), (7, -26), (14, 10), (19, 4), (38, 4)]
    a.layer(
        group(path(beat, closed=False), stroke(WHITE, 6, 30)),
        group(path(beat, closed=False), stroke(WHITE, 6),
              trim(keys((0, 0), (40, 0), (90, 100), (120, 100)), keys((0, 0), (50, 100), (120, 100)))),
        name="Heartbeat",
    )
    return a


def shield(tint):
    return group(
        path([(0, -34), (28, -24), (28, 0), (0, 34), (-28, 0), (-28, -24)],
             tangents=[((0, 0), (0, 0)), ((0, 0), (0, 0)), ((0, 0), (0, 18)), ((14, -6), (-14, -6)), ((0, 18), (0, 0)), ((0, 0), (0, 0))]),
        fill(tint),
    )


def security_check():
    a = badge("Security Check", GREEN)
    check = group(path([(-12, 0), (-3, 10), (14, -10)], closed=False), stroke(GREEN, 7),
                  trim(0, keys((0, 0), (20, 0), (48, 100), (120, 100))),
                  o=keys((0, 100), (100, 100), (116, 0), (120, 0)))
    a.layer(group(shield(WHITE), check, s=keys((0, (100, 100)), (48, (100, 100)), (58, (106, 106)), (70, (100, 100)), (120, (100, 100)))), name="Shield")
    return a


def settings():
    a = badge("Settings", GRAY)
    a.layer(
        group(gear(34, 26, 8), fill(WHITE), group(ellipse(22), fill(GRAY)), r=keys((0, 0), (120, 90), ease=LINEAR)),
        name="Gear",
    )
    return a


# MARK: - Shared animations

def scanning():
    a = badge("Scanning", BLUE, frames=120)
    lens = group(
        group(ellipse(30), stroke(WHITE, 6)),
        group(ellipse(30), fill(WHITE, 25)),
        group(rect(7, 18, 0, 24, 3.5), fill(WHITE), r=-45),
        r=keys((0, 0), (120, 360), ease=LINEAR),
    )
    orbit = group(group(lens, p=(14, 0)), r=keys((0, 0), (120, -360), ease=LINEAR))
    a.layer(group(*document(BLUE, 40, 50), o=85), orbit, p=(96, 96), name="Search")
    return a


def cleaning():
    a = badge("Cleaning", BLUE, frames=120)
    a.layer(*trash_can(BLUE,
                       lid_rotation=keys((0, -30), (90, -30), (104, 2, EASE_OUT), (112, 0), (120, -30)),
                       lid_lift=keys((0, (0, -10)), (90, (0, -10)), (104, (0, 0)), (114, (0, 0)), (120, (0, -10)))),
            p=(100, 112), s=(85, 85), name="Can")
    papers = []
    for index, x in enumerate((-10, 6, -2)):
        start = index * 22
        papers.append(group(
            group(rect(18, 22, 0, 0, 3), fill(WHITE)),
            group(rect(10, 3, 0, -4, 1.5), fill(BLUE, 55)),
            p=keys((0, (x, -62)), (start, (x, -62)), (start + 30, (x * 0.4, -2)), (120, (x * 0.4, -2))),
            r=keys((0, 0), (start, 0), (start + 30, 50 + index * 40), (120, 50 + index * 40)),
            o=keys((0, 0), (start, 0), (start + 4, 100), (start + 26, 100), (start + 32, 0), (120, 0)),
            s=keys((0, (100, 100)), (start, (100, 100)), (start + 30, (60, 60)), (120, (60, 60))),
        ))
    a.layer(*papers, p=(100, 112), name="Papers")
    return a


def success():
    a = Animation("Success", 90)
    a.layer(group(ellipse(132), fill(GREEN),
                  s=keys((0, (0, 0)), (14, (110, 110), EASE_OUT), (22, (100, 100)), (90, (100, 100)))), name="Badge")
    a.layer(group(path([(-26, 2), (-8, 20), (28, -18)], closed=False), stroke(WHITE, 12),
                  trim(0, keys((0, 0), (14, 0), (36, 100, EASE_OUT), (90, 100)))), name="Check")
    dots = []
    for index in range(8):
        angle = math.radians(index * 45 + 22.5)
        near, far = (60 * math.cos(angle), 60 * math.sin(angle)), (88 * math.cos(angle), 88 * math.sin(angle))
        dots.append(group(ellipse(9), fill(GREEN if index % 2 else YELLOW),
                          p=keys((0, near), (12, near), (40, far, EASE_OUT), (90, far)),
                          o=keys((0, 0), (12, 0), (16, 100), (36, 100), (48, 0), (90, 0))))
    a.layer(*dots, name="Burst")
    return a


def welcome():
    a = badge("Welcome", BLUE, frames=150)
    screen = group(
        group(rect(76, 52, 0, -6, 7), fill(WHITE)),
        group(rect(66, 42, 0, -6, 3), fill(BLUE, 22)),
        group(rect(10, 10, 0, 25), fill(WHITE)),
        group(rect(34, 5, 0, 31, 2.5), fill(WHITE)),
    )
    chart = group(
        group(ellipse(26), stroke(BLUE, 7, 30, cap=1)),
        group(ellipse(26), stroke(BLUE, 7, cap=1), trim(0, keys((0, 0), (60, 70), (120, 70), (150, 0)))),
        p=(0, -6), r=-90,
    )
    sparkles = [
        group(star(11), fill(WHITE), p=(40, -38), s=keys((0, (0, 0)), (30, (110, 110)), (50, (100, 100)), (90, (0, 0)), (150, (0, 0)))),
        group(star(8), fill(WHITE), p=(-42, -30), s=keys((0, (0, 0)), (60, (0, 0)), (85, (110, 110)), (105, (100, 100)), (140, (0, 0)), (150, (0, 0)))),
    ]
    a.layer(screen, chart, *sparkles, name="Mac")
    return a


def privacy():
    a = badge("Privacy", INDIGO, frames=150)
    shackle = group(arc(15, 180, 360), path([(-15, 0), (-15, 10)], closed=False), path([(15, 0), (15, 10)], closed=False),
                    stroke(WHITE, 7, cap=1),
                    p=keys((0, (0, -26)), (30, (0, -26)), (48, (0, -16), EASE_OUT), (120, (0, -16)), (140, (0, -26)), (150, (0, -26))))
    body = group(rect(48, 38, 0, 10, 8), fill(WHITE))
    keyhole = group(ellipse(10, 10, 0, 6), rect(5, 12, 0, 13, 2), fill(INDIGO))
    a.layer(shackle, body, keyhole, p=(100, 102), name="Lock")
    return a


def access():
    a = badge("Full Disk Access", ORANGE, frames=150)
    key = group(
        group(ellipse(26), stroke(WHITE, 7), p=(-20, 0)),
        group(rect(36, 7, 12, 0, 3.5), fill(WHITE)),
        group(rect(6, 12, 22, 6, 2), fill(WHITE)),
        group(rect(6, 9, 30, 5, 2), fill(WHITE)),
        p=keys((0, (-14, 0)), (40, (6, 0), EASE_OUT), (120, (6, 0)), (150, (-14, 0))),
        r=keys((0, 0), (40, 0), (60, 90), (110, 90), (130, 0), (150, 0)),
    )
    a.layer(key, name="Key")
    return a


ANIMATIONS = {
    "dashboard": dashboard,
    "smartCare": smart_care,
    "storageAnalyzer": storage_analyzer,
    "smartJunk": smart_junk,
    "duplicates": duplicates,
    "similarPhotos": similar_photos,
    "largeOldFiles": large_old_files,
    "downloads": downloads,
    "cloudDownloads": cloud_downloads,
    "developerCleanup": developer_cleanup,
    "fileBrowser": file_browser,
    "applications": applications,
    "cleanupHistory": cleanup_history,
    "trash": trash,
    "diagnostics": diagnostics,
    "securityCheck": security_check,
    "settings": settings,
    "scanning": scanning,
    "cleaning": cleaning,
    "success": success,
    "welcome": welcome,
    "privacy": privacy,
    "access": access,
}


def main():
    os.makedirs(OUTPUT, exist_ok=True)
    for name, build in ANIMATIONS.items():
        data = build().json()
        with open(os.path.join(OUTPUT, f"lottie-{name}.json"), "w") as file:
            json.dump(data, file, separators=(",", ":"))
            file.write("\n")
    print(f"Wrote {len(ANIMATIONS)} animations to {os.path.normpath(OUTPUT)}", file=sys.stderr)


if __name__ == "__main__":
    main()
