#!/usr/bin/env python3
"""Renders every SkyDock brand asset from code, so the brand stays consistent and reproducible.

    pip install pillow numpy cairosvg      # cairosvg needs the Cairo library (brew install cairo)
    python3 scripts/brand/render.py

Writes:
  Brand/icon.svg, Brand/glyph.svg           vector masters (the icon SVG has no soft shadows)
  Brand/icon-1024.png, Brand/icon-256.png   the app icon, on Apple's macOS icon grid
  Brand/glyph-{black,white}.png             the monochrome mark
  Brand/lockup-{light,dark}.png             icon + wordmark
  Brand/banner-{light,dark}.png             README hero (light and dark appearance)
  Brand/social-preview.png                  GitHub social preview, 1280×640
  Resources/AppIcon-1024.png                source for AppIcon.icns (build-app.sh)
  Resources/dmg-background.png (+ @2x)      installer window background

Shapes are drawn as SVG (rendered with cairosvg); soft shadows and glows are composited with
Pillow. Static images use Inter (SIL OFL, Brand/fonts): Apple's SF fonts may not be used in
logos or images. Inside the app, text always uses the system font.
"""
import io
import math
import os

import cairosvg
import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
BRAND = os.path.join(ROOT, "Brand")
RESOURCES = os.path.join(ROOT, "Resources")
FONT_DISPLAY = os.path.join(BRAND, "fonts", "InterDisplay-SemiBold.ttf")
FONT_TEXT = os.path.join(BRAND, "fonts", "Inter-Medium.ttf")

# Brand palette (also documented in Brand/README.md and mirrored in the app's design tokens).
DAYBREAK = "#A8E0FF"   # top of the sky
SKY = "#4BA3FF"        # primary brand blue
DEEP_SKY = "#2C5BE6"   # bottom of the sky
DUSK = "#5B4CF5"       # secondary, for depth
ISLAND = "#0B0B0F"     # the island
CLOUD = "#FFFFFF"
NIGHT_TOP, NIGHT_BOTTOM = "#0A1024", "#1A2A66"
INK = "#0B1B3F"        # text on light backgrounds


# MARK: - Geometry

def squircle_path(cx, cy, half, n=5.0, steps=720):
    """Superellipse |x|^n + |y|^n = 1: the continuous-curvature outline of macOS icons."""
    pts = []
    for i in range(steps):
        t = 2 * math.pi * i / steps
        c, s = math.cos(t), math.sin(t)
        x = cx + half * math.copysign(abs(c) ** (2 / n), c)
        y = cy + half * math.copysign(abs(s) ** (2 / n), s)
        pts.append(f"{x:.2f},{y:.2f}")
    return "M" + " L".join(pts) + " Z"


def cloud_shapes(base_y, bumps, left, right, bottom):
    """A cloud bank: circles sitting on a flat base. Wrap in a <g> that sets fill and opacity,
    so overlaps don't double up."""
    shapes = [f'<rect x="{left}" y="{base_y}" width="{right - left}" height="{bottom - base_y}"/>']
    shapes += [f'<circle cx="{x:.1f}" cy="{base_y}" r="{r:.1f}"/>' for x, r in bumps]
    return "".join(shapes)


def svg(width, height, body, defs=""):
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}" '
            f'viewBox="0 0 {width} {height}"><defs>{defs}</defs>{body}</svg>')


def raster(svg_text, width, height):
    png = cairosvg.svg2png(bytestring=svg_text.encode(), output_width=width, output_height=height)
    return Image.open(io.BytesIO(png)).convert("RGBA")


def shadow(layer, offset_y, blur, opacity, color=(0, 0, 0)):
    """A soft shadow from a layer's alpha."""
    alpha = layer.getchannel("A").point(lambda a: int(a * opacity))
    out = Image.new("RGBA", layer.size, color + (0,))
    out.putalpha(alpha)
    out = out.filter(ImageFilter.GaussianBlur(blur))
    moved = Image.new("RGBA", layer.size, (0, 0, 0, 0))
    moved.alpha_composite(out, (0, offset_y))
    return moved


def masked(layer, mask_layer):
    out = layer.copy()
    a = np.minimum(np.array(layer.getchannel("A"), dtype=np.uint16),
                   np.array(mask_layer.getchannel("A"), dtype=np.uint16))
    out.putalpha(Image.fromarray(a.astype(np.uint8)))
    return out


# MARK: - App icon (1024 canvas, 824 body: Apple's macOS icon grid)

C = 1024
BODY = squircle_path(512, 512, 412)
ISLAND_RECT = (232, 322, 560, 156)  # x, y, w, h


def icon_body_svg():
    defs = f"""
      <linearGradient id="sky" x1="0" y1="100" x2="0" y2="924" gradientUnits="userSpaceOnUse">
        <stop offset="0" stop-color="{DAYBREAK}"/><stop offset="0.52" stop-color="{SKY}"/>
        <stop offset="1" stop-color="{DEEP_SKY}"/></linearGradient>
      <radialGradient id="light" cx="512" cy="250" r="470" gradientUnits="userSpaceOnUse">
        <stop offset="0" stop-color="#FFFFFF" stop-opacity="0.50"/>
        <stop offset="1" stop-color="#FFFFFF" stop-opacity="0"/></radialGradient>
      <linearGradient id="cloudFront" x1="0" y1="770" x2="0" y2="924" gradientUnits="userSpaceOnUse">
        <stop offset="0" stop-color="#FFFFFF"/><stop offset="1" stop-color="#E4EEFF"/></linearGradient>
      <clipPath id="body"><path d="{BODY}"/></clipPath>"""
    back = cloud_shapes(806, [(110, 62), (215, 92), (335, 70), (450, 108), (575, 78), (695, 104), (815, 74),
                              (925, 92)], 0, C, C)
    front = cloud_shapes(872, [(55, 70), (170, 94), (290, 68), (395, 86), (510, 60), (620, 100), (750, 78),
                               (870, 94), (985, 70)], 0, C, C)
    body = f"""
      <path d="{BODY}" fill="url(#sky)"/>
      <g clip-path="url(#body)">
        <rect x="0" y="0" width="{C}" height="{C}" fill="url(#light)"/>
        <g fill="#FFFFFF" opacity="0.45">{back}</g>
        <g fill="url(#cloudFront)">{front}</g>
      </g>"""
    return svg(C, C, body, defs)


def island_svg():
    x, y, w, h = ISLAND_RECT
    cy = y + h / 2
    bars = [(640, 46), (668, 86), (696, 62), (724, 104)]
    defs = f"""
      <linearGradient id="isl" x1="0" y1="{y}" x2="0" y2="{y + h}" gradientUnits="userSpaceOnUse">
        <stop offset="0" stop-color="#1C1C24"/><stop offset="1" stop-color="{ISLAND}"/></linearGradient>
      <linearGradient id="gloss" x1="0" y1="{y}" x2="0" y2="{cy}" gradientUnits="userSpaceOnUse">
        <stop offset="0" stop-color="#FFFFFF" stop-opacity="0.16"/>
        <stop offset="1" stop-color="#FFFFFF" stop-opacity="0"/></linearGradient>
      <linearGradient id="art" x1="262" y1="{cy - 50}" x2="362" y2="{cy + 50}" gradientUnits="userSpaceOnUse">
        <stop offset="0" stop-color="#FF8CC6"/><stop offset="1" stop-color="#7C5CF7"/></linearGradient>
      <linearGradient id="bar" x1="0" y1="{cy - 55}" x2="0" y2="{cy + 55}" gradientUnits="userSpaceOnUse">
        <stop offset="0" stop-color="#A5F0FF"/><stop offset="1" stop-color="#4FB6FF"/></linearGradient>"""
    bar_shapes = "".join(
        f'<rect x="{bx}" y="{cy - bh / 2}" width="18" height="{bh}" rx="9" fill="url(#bar)"/>' for bx, bh in bars)
    body = f"""
      <rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{h / 2}" fill="url(#isl)"/>
      <rect x="{x + 6}" y="{y + 5}" width="{w - 12}" height="{h / 2}" rx="{h / 2 - 6}" fill="url(#gloss)"/>
      <rect x="{x + 1.5}" y="{y + 1.5}" width="{w - 3}" height="{h - 3}" rx="{h / 2 - 1.5}"
            fill="none" stroke="#FFFFFF" stroke-opacity="0.10" stroke-width="3"/>
      <rect x="264" y="{cy - 50}" width="100" height="100" rx="28" fill="url(#art)"/>
      <circle cx="314" cy="{cy}" r="17" fill="#FFFFFF" fill-opacity="0.92"/>
      <circle cx="512" cy="{cy}" r="19" fill="#17171E"/>
      <circle cx="512" cy="{cy}" r="9" fill="#243453"/>
      <circle cx="508" cy="{cy - 4}" r="3" fill="#7FA8FF" fill-opacity="0.8"/>
      {bar_shapes}"""
    return svg(C, C, body, defs)


def render_icon(size=1024):
    body = raster(icon_body_svg(), C, C)
    island = raster(island_svg(), C, C)
    canvas = Image.new("RGBA", (C, C), (0, 0, 0, 0))
    canvas.alpha_composite(shadow(body, 12, 22, 0.30))          # icon drop shadow (macOS template)
    canvas.alpha_composite(body)
    canvas.alpha_composite(masked(shadow(island, 18, 20, 0.45), body))
    canvas.alpha_composite(island)
    return canvas if size == C else canvas.resize((size, size), Image.LANCZOS)


def icon_master_svg():
    """Flat vector master: the body and island together (no soft shadows)."""
    body = icon_body_svg()
    island = island_svg()
    inner_body = body[body.index("<defs>"):body.rindex("</svg>")]
    inner_island = island[island.index("<defs>"):island.rindex("</svg>")]
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="{C}" height="{C}" viewBox="0 0 {C} {C}">'
            f'{inner_body}{inner_island}</svg>')


# MARK: - Glyph (monochrome mark: the island with an activity and audio bars)

def glyph_svg(color="#000000", size=64):
    """The island as one shape with even-odd cut-outs (artwork tile and audio bars). Proportions
    match the in-app menu bar glyph (BrandGlyph.swift), which is drawn on a 22 x 16 pt canvas."""
    k = size / 22
    def rr(x, y, w, h, r):
        return (f"M{(x + r) * k:.3f},{y * k:.3f} h{(w - 2 * r) * k:.3f} a{r * k:.3f},{r * k:.3f} 0 0 1 {r * k:.3f},{r * k:.3f} "
                f"v{(h - 2 * r) * k:.3f} a{r * k:.3f},{r * k:.3f} 0 0 1 {-r * k:.3f},{r * k:.3f} h{-(w - 2 * r) * k:.3f} "
                f"a{r * k:.3f},{r * k:.3f} 0 0 1 {-r * k:.3f},{-r * k:.3f} v{-(h - 2 * r) * k:.3f} "
                f"a{r * k:.3f},{r * k:.3f} 0 0 1 {r * k:.3f},{-r * k:.3f} Z")
    y0 = (22 - 10) / 2                       # centered vertically in a square viewBox
    parts = [rr(1, y0, 20, 10, 5),           # the island
             rr(3.5, y0 + 2.5, 5, 5, 1.6)]   # artwork tile
    for bx, bh in [(12.6, 3.2), (14.6, 5.6), (16.6, 4.2)]:
        parts.append(rr(bx, y0 + 5 - bh / 2, 1.4, bh, 0.7))
    return svg(size, size, f'<path d="{" ".join(parts)}" fill="{color}" fill-rule="evenodd"/>')


# MARK: - Type

def font(path, px):
    return ImageFont.truetype(path, px)


def text(draw, xy, value, typeface, fill, anchor="la", tracking=0.0):
    """Draws text with optional tracking (in em) since Pillow has no letter-spacing."""
    if tracking == 0:
        draw.text(xy, value, font=typeface, fill=fill, anchor=anchor)
        return
    width = sum(typeface.getlength(ch) for ch in value) + tracking * typeface.size * (len(value) - 1)
    x, y = xy
    if anchor[0] == "m":
        x -= width / 2
    for ch in value:
        draw.text((x, y), ch, font=typeface, fill=fill, anchor="l" + anchor[1])
        x += typeface.getlength(ch) + tracking * typeface.size


def hex_rgb(h):
    h = h.lstrip("#")
    return tuple(int(h[i:i + 2], 16) for i in (0, 2, 4))


def vertical_gradient(w, h, top, bottom):
    t = np.linspace(0, 1, h)[:, None, None]
    a, b = np.array(hex_rgb(top), float), np.array(hex_rgb(bottom), float)
    rows = (a + (b - a) * t).astype(np.uint8)
    return Image.fromarray(np.repeat(rows, w, axis=1), "RGB").convert("RGBA")


def radial_light(w, h, cx, cy, r, opacity, color=(255, 255, 255)):
    yy, xx = np.mgrid[0:h, 0:w]
    d = np.sqrt((xx - cx) ** 2 + (yy - cy) ** 2) / r
    a = (np.clip(1 - d, 0, 1) ** 1.6 * 255 * opacity).astype(np.uint8)
    out = Image.new("RGBA", (w, h), color + (0,))
    out.putalpha(Image.fromarray(a))
    return out


def cloud_bumps(width, step, r_min, r_max, phase):
    """Deterministic, irregular bumps across a width (no randomness, so renders are stable)."""
    bumps, i, x = [], 0, -step / 2
    while x < width + step:
        wave = 0.5 + 0.5 * math.sin(i * 2.39996 + phase) * math.cos(i * 0.9 + phase / 2)
        bumps.append((x, r_min + (r_max - r_min) * wave))
        x += step * (0.75 + 0.5 * (0.5 + 0.5 * math.sin(i * 1.7 + phase)))
        i += 1
    return bumps


def clouds(w, h, base, scale, opacity_back, opacity_front, tint="#FFFFFF"):
    back = cloud_shapes(base, cloud_bumps(w, 110 * scale, 40 * scale, 92 * scale, 0.7), 0, w, h)
    front = cloud_shapes(base + 46 * scale, cloud_bumps(w, 96 * scale, 34 * scale, 80 * scale, 2.1), 0, w, h)
    body = (f'<g fill="{tint}" opacity="{opacity_back}">{back}</g>'
            f'<g fill="{tint}" opacity="{opacity_front}">{front}</g>')
    return raster(svg(w, h, body), w, h)


# MARK: - Compositions

def lockup(dark):
    w, h = 1200, 360
    img = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    icon = render_icon(300)
    img.alpha_composite(icon, (20, 30))
    d = ImageDraw.Draw(img)
    text(d, (350, 180), "SkyDock", font(FONT_DISPLAY, 150), "#FFFFFF" if dark else INK, anchor="lm",
         tracking=-0.02)
    return img


def banner(dark, w=1280, h=640, social=False):
    top, bottom = (NIGHT_TOP, NIGHT_BOTTOM) if dark else ("#CFEFFF", "#6FB8FF")
    img = vertical_gradient(w, h, top, bottom)
    img.alpha_composite(radial_light(w, h, w / 2, h * 0.32, w * 0.55, 0.28 if dark else 0.55,
                                     (120, 170, 255) if dark else (255, 255, 255)))
    img.alpha_composite(clouds(w, h, int(h * 0.90), h / 640, 0.08 if dark else 0.45, 0.13 if dark else 0.92,
                            "#9DB4FF" if dark else "#FFFFFF"))
    icon = render_icon(220)
    img.alpha_composite(icon, ((w - 220) // 2, int(h * 0.09)))
    d = ImageDraw.Draw(img)
    ink, sub = ("#FFFFFF", "#B9C8EE") if dark else (INK, "#24406E")
    text(d, (w / 2, h * 0.53), "SkyDock", font(FONT_DISPLAY, 92), ink, anchor="mm", tracking=-0.02)
    text(d, (w / 2, h * 0.645), "A free live island for your MacBook notch", font(FONT_TEXT, 32), sub, anchor="mm")
    text(d, (w / 2, h * 0.725), "Apple silicon & Intel  ·  macOS 13 or later  ·  Open source",
         font(FONT_TEXT, 22), sub, anchor="mm")
    return img.convert("RGB")


def dmg_background(scale):
    w, h = 660 * scale, 400 * scale
    img = vertical_gradient(w, h, "#F6FAFF", "#DCEBFF")
    img.alpha_composite(clouds(w, h, int(h * 0.94), h / 400 * 0.42, 0.5, 0.95))
    d = ImageDraw.Draw(img)
    # Finder places the app at x=170 and Applications at x=490 (y=185), icons 128 pt.
    y = 185 * scale
    x0, x1 = 252 * scale, 408 * scale
    arrow = (f'<path d="M{x0},{y} C{x0 + 50 * scale},{y - 26 * scale} {x1 - 50 * scale},{y - 26 * scale} {x1},{y}" '
             f'fill="none" stroke="{SKY}" stroke-width="{4 * scale}" stroke-linecap="round" stroke-dasharray="{0.1 * scale} {12 * scale}"/>'
             f'<path d="M{x1 - 14 * scale},{y - 13 * scale} L{x1 + 2 * scale},{y} L{x1 - 16 * scale},{y + 9 * scale}" fill="none" '
             f'stroke="{SKY}" stroke-width="{4 * scale}" stroke-linecap="round" stroke-linejoin="round"/>')
    img.alpha_composite(raster(svg(w, h, arrow), w, h))
    text(d, (w / 2, 300 * scale), "Drag SkyDock into Applications", font(FONT_TEXT, 16 * scale), "#3A4C6B", anchor="mm")
    text(d, (w / 2, 326 * scale), "Then open it from Applications or Spotlight", font(FONT_TEXT, 12 * scale), "#6A7C99",
         anchor="mm")
    return img.convert("RGB")


def main():
    os.makedirs(BRAND, exist_ok=True)
    with open(os.path.join(BRAND, "icon.svg"), "w") as f:
        f.write(icon_master_svg())
    with open(os.path.join(BRAND, "glyph.svg"), "w") as f:
        f.write(glyph_svg())

    icon = render_icon(1024)
    icon.save(os.path.join(BRAND, "icon-1024.png"), optimize=True)
    icon.resize((256, 256), Image.LANCZOS).save(os.path.join(BRAND, "icon-256.png"), optimize=True)
    icon.save(os.path.join(RESOURCES, "AppIcon-1024.png"), optimize=True)

    raster(glyph_svg("#000000", 64), 256, 256).save(os.path.join(BRAND, "glyph-black.png"), optimize=True)
    raster(glyph_svg("#FFFFFF", 64), 256, 256).save(os.path.join(BRAND, "glyph-white.png"), optimize=True)

    lockup(False).save(os.path.join(BRAND, "lockup-light.png"), optimize=True)
    lockup(True).save(os.path.join(BRAND, "lockup-dark.png"), optimize=True)
    banner(False).save(os.path.join(BRAND, "banner-light.png"), optimize=True)
    banner(True).save(os.path.join(BRAND, "banner-dark.png"), optimize=True)
    banner(False).save(os.path.join(BRAND, "social-preview.png"), optimize=True)

    dmg_background(1).save(os.path.join(RESOURCES, "dmg-background.png"), optimize=True, dpi=(72, 72))
    dmg_background(2).save(os.path.join(RESOURCES, "dmg-background@2x.png"), optimize=True, dpi=(144, 144))
    print("Brand assets written to Brand/ and Resources/")


if __name__ == "__main__":
    main()
