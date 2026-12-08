#!/usr/bin/env python3
"""Generates the Macnolia app icon as Icon Composer documents (.icon) and renders previews.

Usage:
    python3 Tools/icon/make_icon.py            # writes all candidates to docs/icon/candidates
    python3 Tools/icon/make_icon.py --ship D   # also writes App/Resources/AppIcon.icon from candidate D

Each candidate is a magnolia bloom seen slightly from above: translucent glass petals
(Icon Composer adds the specular edges and depth), a luminous heart, on a deep gradient.
Petals are separate layers so the system lights each one; light, dark and tinted
appearances get their own petal artwork. Rendering uses Xcode's ictool.
"""
import json
import math
import os
import shutil
import subprocess
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
ICTOOL = "/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool"
SIZE = 1024
BASE_STOP, BODY_STOP = 0.16, 0.55

# Palettes. "glacier" (shipped since 17 Nov 2026): cool white tips, ice-blue bodies, ocean-blue
# bases, on a gradient from deep sea to midnight. "magnolia" is the first, purple version, kept
# so docs/icon/candidates can still be rebuilt. Choose with --palette (default glacier).
PALETTES = {
    "magnolia": dict(
        light={"tip": "#FFFBFD", "body": "#F7B9D3", "base": "#B02A86", "deep": "#6B2AA8"},
        dark={"tip": "#FCEAF3", "body": "#E890BC", "base": "#9A1F7A", "deep": "#4E1F8C"},
        inner_light={"tip": "#FFFFFF", "body": "#FCE3EE", "base": "#D2589E", "deep": "#8A2D9C"},
        inner_dark={"tip": "#FFF4F9", "body": "#F4C3DA", "base": "#B83C8C", "deep": "#5E2496"},
        background={
            "light": ["srgb:0.30196,0.10588,0.44314,1.00000", "srgb:0.07451,0.05490,0.21569,1.00000"],
            "dark": ["srgb:0.16471,0.05882,0.25490,1.00000", "srgb:0.02745,0.02353,0.08627,1.00000"],
        },
        cone_base="#E7A7C4", halo_rim="#FFB3D6", glow=("#C2408F", "#8E2C7E"), heart_rim="#FF9BCB"),
    "glacier": dict(
        light={"tip": "#F8FCFF", "body": "#B9DDF8", "base": "#1F6FC4", "deep": "#123C8C"},
        dark={"tip": "#EDF6FF", "body": "#8EC3EE", "base": "#1760B0", "deep": "#0C2C6C"},
        inner_light={"tip": "#FFFFFF", "body": "#E0F0FD", "base": "#3E90DA", "deep": "#1C52A6"},
        inner_dark={"tip": "#F3F9FF", "body": "#BCDCF6", "base": "#2B7BC6", "deep": "#14408E"},
        background={
            "light": ["srgb:0.06275,0.25490,0.48627,1.00000", "srgb:0.02353,0.09412,0.21961,1.00000"],
            "dark": ["srgb:0.04314,0.14118,0.28627,1.00000", "srgb:0.00784,0.03137,0.07843,1.00000"],
        },
        cone_base="#A6D2F2", halo_rim="#A8D8FF", glow=("#2F8FE0", "#1C5CA6"), heart_rim="#8CCBFF"),
}
TINT = {"tip": "#FFFFFF", "body": "#E6E6E6", "base": "#9A9A9A", "deep": "#7A7A7A"}


def use_palette(name):
    global LIGHT, DARK, INNER, BACKGROUND, CONE_BASE, HALO_RIM, GLOW, HEART_RIM
    p = PALETTES[name]
    LIGHT, DARK, BACKGROUND = p["light"], p["dark"], p["background"]
    INNER = {"light": p["inner_light"], "dark": p["inner_dark"],
             "tinted": {"tip": "#FFFFFF", "body": "#F0F0F0", "base": "#A8A8A8", "deep": "#808080"}}
    CONE_BASE, HALO_RIM, GLOW, HEART_RIM = p["cone_base"], p["halo_rim"], p["glow"], p["heart_rim"]


def petal_path(length, width, cup=0.0, point=0.0):
    """A magnolia petal pointing up from the origin: narrow base, broad tip.
    `point` (0...1) draws the tip in to a soft point."""
    L, W = length, width
    c = cup * W - point * L * 0.06
    return (
        f"M 0 0 "
        f"C {W * 0.55:.1f} {-L * 0.10:.1f} {W * 1.00:.1f} {-L * 0.45:.1f} {W * 0.86:.1f} {-L * 0.74:.1f} "
        f"C {W * 0.70:.1f} {-L * 0.97 - c:.1f} {W * 0.20 * (1 - point):.1f} {-L * 1.02:.1f} 0 {-L:.1f} "
        f"C {-W * 0.20 * (1 - point):.1f} {-L * 1.02:.1f} {-W * 0.70:.1f} {-L * 0.97 - c:.1f} {-W * 0.86:.1f} {-L * 0.74:.1f} "
        f"C {-W * 1.00:.1f} {-L * 0.45:.1f} {-W * 0.55:.1f} {-L * 0.10:.1f} 0 0 Z"
    )


# Inner petals show their paler inside face (set by use_palette).


def petal_svg(p, colors, center, tilt, look="light"):
    if p.get("inner"):
        colors = INNER[look]
    cx, cy = center
    L, W = p["length"], p["width"]
    ox, oy = p.get("offset", (0, 0))
    gid = "g"
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{SIZE}" height="{SIZE}" viewBox="0 0 {SIZE} {SIZE}">
  <defs>
    <linearGradient id="{gid}" gradientUnits="userSpaceOnUse" x1="0" y1="0" x2="0" y2="{-L:.1f}">
      <stop offset="0" stop-color="{colors['deep']}"/>
      <stop offset="{BASE_STOP:.2f}" stop-color="{colors['base']}"/>
      <stop offset="{BODY_STOP:.2f}" stop-color="{colors['body']}"/>
      <stop offset="1" stop-color="{colors['tip']}"/>
    </linearGradient>
  </defs>
  <g transform="translate({cx + ox:.1f} {cy + oy:.1f}) scale(1 {tilt}) rotate({p['angle']})">
    <path d="{petal_path(L, W, p.get('cup', 0.0), p.get('point', 0.0))}" fill="url(#{gid})" fill-opacity="{p.get('opacity', 0.94)}"/>
    {midrib(L) if p.get('midrib') else ''}
  </g>
</svg>
"""


def midrib(L):
    """A faint vein down the middle, which makes a petal read as waxy and real."""
    return (f'<path d="M 0 {-L * 0.08:.1f} C 6 {-L * 0.35:.1f} 4 {-L * 0.62:.1f} 0 {-L * 0.86:.1f}" '
            f'stroke="#FFFFFF" stroke-opacity="0.22" stroke-width="4" fill="none" stroke-linecap="round"/>')


def cone_svg(center, tilt, offset, dark=False, glow=120):
    """The magnolia's upright cone-like centre: a creamy cone dotted with stamens, softly lit."""
    cx, cy = center[0] + offset[0], center[1] + offset[1]
    top, base = "#F6F0C8" if not dark else "#EFE6B4", CONE_BASE
    dots = []
    for row in range(6):
        y = cy - 78 + row * 20
        half = 9 + row * 3.2
        for k in (-1, 0, 1):
            dots.append(f'<ellipse cx="{cx + k * half * 0.8 + (row % 2) * 3:.1f}" cy="{y:.1f}" rx="3.6" ry="3" fill="#B98A3E" fill-opacity="0.4"/>')
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{SIZE}" height="{SIZE}" viewBox="0 0 {SIZE} {SIZE}">
  <defs>
    <radialGradient id="halo" cx="0.5" cy="0.5" r="0.5">
      <stop offset="0" stop-color="#FFF6DA" stop-opacity="0.85"/>
      <stop offset="0.45" stop-color="{HALO_RIM}" stop-opacity="0.35"/>
      <stop offset="1" stop-color="{HALO_RIM}" stop-opacity="0"/>
    </radialGradient>
    <linearGradient id="cone" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="{top}"/>
      <stop offset="1" stop-color="{base}"/>
    </linearGradient>
  </defs>
  <ellipse cx="{cx}" cy="{cy - 10}" rx="{glow}" ry="{glow * tilt:.1f}" fill="url(#halo)"/>
  <path d="M {cx} {cy - 104} C {cx + 22} {cy - 96} {cx + 34} {cy - 20} {cx + 32} {cy + 40}
           C {cx + 16} {cy + 52} {cx - 16} {cy + 52} {cx - 32} {cy + 40}
           C {cx - 34} {cy - 20} {cx - 22} {cy - 96} {cx} {cy - 104} Z" fill="url(#cone)"/>
  {''.join(dots)}
</svg>
"""


def glow_svg(center, dark=False):
    """A soft bloom of colour behind the flower so it floats on the gradient."""
    cx, cy = center
    c = GLOW[1] if dark else GLOW[0]
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{SIZE}" height="{SIZE}" viewBox="0 0 {SIZE} {SIZE}">
  <defs>
    <radialGradient id="bg" cx="0.5" cy="0.5" r="0.5">
      <stop offset="0" stop-color="{c}" stop-opacity="0.55"/>
      <stop offset="1" stop-color="{c}" stop-opacity="0"/>
    </radialGradient>
  </defs>
  <ellipse cx="{cx}" cy="{cy}" rx="440" ry="360" fill="url(#bg)"/>
</svg>
"""


def heart_svg(center, tilt, dark=False, glow=230, heart_offset=(0, 0), strength=1.0):
    cx, cy = center[0] + heart_offset[0], center[1] + heart_offset[1]
    core = "#FFF3C4" if not dark else "#FFE7A8"
    rim = HEART_RIM
    dots = []
    r, dot = 34 * glow / 230 + 12, 11 * glow / 230 + 3
    for i in range(9):
        a = i / 9 * 2 * math.pi
        dots.append(
            f'<ellipse cx="{cx + r * math.cos(a):.1f}" cy="{cy + r * math.sin(a) * tilt:.1f}" rx="{dot:.1f}" ry="{dot * tilt:.1f}" fill="#FFE29A" fill-opacity="0.9"/>'
        )
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{SIZE}" height="{SIZE}" viewBox="0 0 {SIZE} {SIZE}">
  <defs>
    <radialGradient id="glow" cx="0.5" cy="0.5" r="0.5">
      <stop offset="0" stop-color="{core}" stop-opacity="{strength}"/>
      <stop offset="0.35" stop-color="{rim}" stop-opacity="{0.75 * strength:.2f}"/>
      <stop offset="1" stop-color="{rim}" stop-opacity="0"/>
    </radialGradient>
  </defs>
  <ellipse cx="{cx}" cy="{cy}" rx="{glow}" ry="{glow * tilt:.1f}" fill="url(#glow)"/>
  <ellipse cx="{cx}" cy="{cy}" rx="{44 * glow / 230 + 14:.1f}" ry="{(44 * glow / 230 + 14) * tilt:.1f}" fill="#FFF8E0" fill-opacity="{0.6 + 0.4 * strength:.2f}"/>
  {''.join(dots)}
</svg>
"""


# Petal sets. Angles are degrees from straight up; the bloom is squashed vertically by
# `tilt` to read as seen slightly from above.
def candidate_a():
    """Chalice: four back petals open wide, three cupped front petals; seven in all."""
    back = [dict(angle=a, length=360, width=128) for a in (-78, -27, 27, 78)]
    front = [dict(angle=a, length=300, width=150, cup=0.25, offset=(0, 30)) for a in (-138, 180, 138)]
    return dict(name="Chalice", center=(512, 560), tilt=0.80, back=back, front=front)


def candidate_b():
    """Star: eight slender petals in two rings, like a star magnolia opened flat."""
    back = [dict(angle=a, length=400, width=96) for a in (0, 90, 180, 270)]
    front = [dict(angle=a, length=340, width=104) for a in (45, 135, 225, 315)]
    return dict(name="Star", center=(512, 530), tilt=0.86, back=back, front=front)


def candidate_c():
    """Cup: six tall petals closed into a tulip-like cup, the classic saucer magnolia."""
    back = [dict(angle=a, length=430, width=150) for a in (-34, 0, 34)]
    front = [dict(angle=a, length=360, width=165, cup=0.3, offset=(dx, 70))
             for a, dx in ((-22, -60), (22, 60), (0, 0))]
    return dict(name="Cup", center=(512, 700), tilt=0.92, back=back, front=front)


def candidate_c2():
    """Cup, refined: seven petals, soft points, deeper bases, the heart glowing inside the cup."""
    back = [dict(angle=a, length=420, width=132, point=0.6) for a in (-50, -17, 17, 50)]
    front = [dict(angle=a, length=350, width=160, cup=0.3, point=0.5, offset=(dx, 64))
             for a, dx in ((-30, -70), (30, 70), (0, 0))]
    return dict(name="Cup refined", center=(512, 700), tilt=0.92, back=back, front=front,
                glow=170, heart_offset=(0, -40), heart_inside=True,
                front_translucency=0.22, back_translucency=0.3)


def candidate_c3():
    """Cup, second refinement: slimmer upright petals (magnolia, not lotus), front petals lower
    so you look into the cup, and the luminous heart in the opening."""
    back = [dict(angle=a, length=455, width=116, point=0.7) for a in (-44, -15, 15, 44)]
    front = [dict(angle=a, length=330, width=142, cup=0.3, point=0.6, offset=(dx, 70))
             for a, dx in ((-26, -64), (26, 64), (0, 0))]
    return dict(name="Cup final", center=(512, 712), tilt=0.92, back=back, front=front,
                glow=112, heart_offset=(0, -226), heart_inside=False, heart_strength=0.7,
                front_translucency=0.22, back_translucency=0.32)


def candidate_d():
    """Magnolia: broad, rounded, waxy petals with a blush base around a visible cone.
    Three pale inner petals stand behind the cone; five outer petals open around it."""
    inner = [dict(angle=a, length=400, width=168, inner=True, midrib=True, offset=(dx, 0))
             for a, dx in ((-24, -30), (24, 30), (0, 0))]
    outer = [dict(angle=a, length=l, width=w, cup=0.18, midrib=True, offset=(dx, dy))
             for a, l, w, dx, dy in ((-62, 330, 160, -40, 40), (62, 330, 160, 40, 40),
                                     (-30, 320, 172, -54, 78), (30, 320, 172, 54, 78), (0, 300, 176, 0, 96))]
    return dict(name="Magnolia", center=(512, 752), tilt=0.9, back=inner, front=outer,
                cone=(0, -238), front_translucency=0.14, back_translucency=0.22)


def candidate_d2():
    """Magnolia, refined: a goblet of broad rounded petals, taller than wide, the cone
    standing in the opening. Seven petals: three pale inner, four outer with blush bases."""
    inner = [dict(angle=a, length=l, width=148, inner=True, midrib=True, offset=(dx, 0))
             for a, l, dx in ((-20, 430, -34), (20, 430, 34), (0, 455, 0))]
    outer = [dict(angle=a, length=l, width=w, cup=0.16, offset=(dx, dy))
             for a, l, w, dx, dy in ((-50, 360, 150, -52, 34), (50, 360, 150, 52, 34),
                                     (-17, 345, 158, -40, 70), (17, 345, 158, 40, 70))]
    return dict(name="Magnolia refined", center=(512, 716), tilt=0.9, back=inner, front=outer,
                cone=(0, -250), front_translucency=0.14, back_translucency=0.2)


def candidate_d3():
    """Magnolia, final: the same petals held more upright, so the bloom is a tall goblet
    rather than a spreading water lily, with the cone rising out of its opening."""
    inner = [dict(angle=a, length=l, width=146, inner=True, midrib=True, offset=(dx, 0))
             for a, l, dx in ((-17, 450, -40), (17, 450, 40), (0, 470, 0))]
    outer = [dict(angle=a, length=l, width=w, cup=0.16, offset=(dx, dy))
             for a, l, w, dx, dy in ((-36, 385, 142, -70, 36), (36, 385, 142, 70, 36),
                                     (-12, 365, 150, -30, 74), (12, 365, 150, 30, 74))]
    return dict(name="Magnolia final", center=(512, 724), tilt=0.9, back=inner, front=outer,
                cone=(0, -262), front_translucency=0.14, back_translucency=0.2)


CANDIDATES = {"A": candidate_a, "B": candidate_b, "C": candidate_c, "C2": candidate_c2, "C3": candidate_c3,
              "D": candidate_d, "D2": candidate_d2, "D3": candidate_d3}


def write_icon(spec, out_dir):
    if os.path.exists(out_dir):
        shutil.rmtree(out_dir)
    assets = os.path.join(out_dir, "Assets")
    os.makedirs(assets)
    center, tilt = spec["center"], spec["tilt"]

    def petal_layers(petals, prefix):
        layers = []
        for i, p in enumerate(petals):
            names = {}
            for look, colors in (("light", LIGHT), ("dark", DARK), ("tinted", TINT)):
                fname = f"{prefix}-{i}-{look}.svg"
                with open(os.path.join(assets, fname), "w") as f:
                    f.write(petal_svg(p, colors, center, tilt, look))
                names[look] = fname
            layers.append({
                "glass": True,
                "image-name-specializations": [
                    {"value": names["light"]},
                    {"appearance": "dark", "value": names["dark"]},
                    {"appearance": "tinted", "value": names["tinted"]},
                ],
                "name": f"{prefix} {i + 1}",
            })
        return layers

    for look in ("light", "dark"):
        if spec.get("cone"):
            with open(os.path.join(assets, f"cone-{look}.svg"), "w") as f:
                f.write(cone_svg(center, tilt, spec["cone"], dark=look == "dark"))
            with open(os.path.join(assets, f"glow-{look}.svg"), "w") as f:
                f.write(glow_svg((center[0], center[1] - 170), dark=look == "dark"))
        with open(os.path.join(assets, f"heart-{look}.svg"), "w") as f:
            f.write(heart_svg(center, tilt, dark=look == "dark", glow=spec.get("glow", 230), heart_offset=spec.get("heart_offset", (0, 0)), strength=spec.get("heart_strength", 1.0)))

    doc = {
        "fill-specializations": [
            {"value": {"linear-gradient": BACKGROUND["light"]}},
            {"appearance": "dark", "value": {"linear-gradient": BACKGROUND["dark"]}},
        ],
        "groups": groups(spec, petal_layers),
        "supported-platforms": {"squares": ["macOS"]},
    }
    with open(os.path.join(out_dir, "icon.json"), "w") as f:
        json.dump(doc, f, indent=2)


def groups(spec, petal_layers):
    heart = {
        "layers": [{
            "glass": False,
            "image-name-specializations": [
                {"value": "heart-light.svg"},
                {"appearance": "dark", "value": "heart-dark.svg"},
            ],
            "name": "heart",
        }],
        "name": "Heart",
        "shadow": {"kind": "none", "opacity": 0},
        "translucency": {"enabled": False, "value": 0},
        "blend-mode": "plus-lighter",
    }
    front = {
        "layers": petal_layers(spec["front"], "front"),
        "name": "Front petals",
        "shadow": {"kind": "layer-color", "opacity": 0.45},
        "translucency": {"enabled": True, "value": spec.get("front_translucency", 0.35)},
    }
    back = {
        "layers": petal_layers(spec["back"], "back"),
        "name": "Back petals",
        "shadow": {"kind": "layer-color", "opacity": 0.5},
        "translucency": {"enabled": True, "value": spec.get("back_translucency", 0.45)},
    }
    if spec.get("cone"):
        def flat(name, file):
            return {
                "layers": [{"glass": False, "name": name.lower(), "image-name-specializations": [
                    {"value": f"{file}-light.svg"}, {"appearance": "dark", "value": f"{file}-dark.svg"}]}],
                "name": name, "shadow": {"kind": "none", "opacity": 0},
                "translucency": {"enabled": False, "value": 0},
            }
        cone = flat("Cone", "cone")
        cone["shadow"] = {"kind": "neutral", "opacity": 0.35}
        glow = flat("Glow", "glow")
        # Top to bottom: outer petals, the cone, inner petals, the glow behind it all.
        return [front, cone, back, glow]
    # The first group is drawn on top. A heart between the petal rings glows through the front.
    return [front, heart, back] if spec.get("heart_inside") else [heart, front, back]


def render(icon, out_png, size, rendition="Default", scale=1):
    subprocess.run([ICTOOL, icon, "--export-image", "--output-file", out_png, "--platform", "macOS",
                    "--rendition", rendition, "--width", str(size), "--height", str(size), "--scale", str(scale)],
                   check=True, capture_output=True)


def main():
    args = sys.argv[1:]
    palette = args[args.index("--palette") + 1] if "--palette" in args else "glacier"
    use_palette(palette)
    out = os.path.join(ROOT, "docs", "icon", "candidates")
    os.makedirs(out, exist_ok=True)
    keys = [args[args.index("--only") + 1]] if "--only" in args else list(CANDIDATES)
    for key in keys:
        spec = CANDIDATES[key]()
        suffix = "" if palette == "magnolia" else f" {palette}"
        icon = os.path.join(out, f"{key}-{spec['name']}{suffix}.icon")
        write_icon(spec, icon)
        for size in (1024, 64, 32, 16):
            render(icon, os.path.join(out, f"{key}-{spec['name']}{suffix}-{size}.png"), size)
        for rendition in ("Dark", "ClearLight", "TintedLight"):
            try:
                render(icon, os.path.join(out, f"{key}-{spec['name']}{suffix}-{rendition}.png"), 512, rendition)
            except subprocess.CalledProcessError as e:
                print(f"{rendition}: {e.stderr.decode(errors='replace').strip()}")
        print("wrote", icon)
    if "--ship" in args:
        key = args[args.index("--ship") + 1]
        spec = CANDIDATES[key]()
        write_icon(spec, os.path.join(ROOT, "App", "Resources", "AppIcon.icon"))
        print("shipped candidate", key, spec["name"])


if __name__ == "__main__":
    main()
