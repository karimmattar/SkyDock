#!/usr/bin/env python3
"""Builds the user guide's pictures and the README demo from SkyDock's own renders.

SkyDock draws its real views with demo data (no personal data, no screen recording):

    SkyDock.app/Contents/MacOS/SkyDock --render-showcase /tmp/showcase

This script then:
  * crops and compresses those renders into docs/images/ (images), and
  * cuts them into a ~30 second captioned demo: docs/media/skydock-demo.mp4 plus a light
    GIF for the README (video), and
  * arranges a few of the docs/images/ pictures on a sky background for the README's feature
    sections: docs/media/readme-*.png (readme).

Usage (macOS, Python 3 with Pillow):
    python3 scripts/docs/make-media.py images /tmp/showcase
    python3 scripts/docs/make-media.py video  /tmp/showcase
    python3 scripts/docs/make-media.py all    /tmp/showcase
    python3 scripts/docs/make-media.py readme          # from docs/images, no renders needed

The MP4 is encoded by scripts/docs/encode-video.swift (AVFoundation), compiled on first use,
so no ffmpeg is needed. Re-run after UI changes to keep the guide in step with the app.
"""

from __future__ import annotations

import math
import subprocess
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont

ROOT = Path(__file__).resolve().parents[2]
IMAGES = ROOT / "docs" / "images"
MEDIA = ROOT / "docs" / "media"

# ---------------------------------------------------------------------------------------------
# Docs images
# ---------------------------------------------------------------------------------------------

# Render name -> docs image name. Island renders are cropped around the island; window renders
# (Settings, tour) are kept whole.
ISLAND_IMAGES = {
    "01-idle": "island-idle",
    "87-idle-hover": "island-peek",
    "70-peek-media": "activity-now-playing-hover",
    "03-compact-timer": "activity-timer",
    "04-banner-command": "banner-command-finished",
    "10-expanded-home": "tab-home",
    "11-expanded-shelf": "tab-shelf",
    "12-expanded-clipboard": "tab-clipboard",
    "13-expanded-dev": "tab-dev",
    "14-expanded-agents": "tab-agents",
    "15-expanded-timer": "tab-timer",
    "16-expanded-system": "tab-system",
    "17-expanded-actions": "tab-actions",
    "18-expanded-notes": "tab-notes",
    "30-virtual-notch-compact": "virtual-notch-activity",
    "31-virtual-notch-expanded": "virtual-notch-open",
    "32-expanded-large-clipboard": "size-large",
    "33-compact-agent-hub": "activity-agent-hub",
    "34-approval": "approval",
    "35-expanded-agents-hub": "agents-hub",
    "36-banner-agent-finished": "banner-agent-finished",
    "37-expanded-agents-terminal": "agents-terminal",
    "71-hud-volume": "hud-volume",
    "72-hud-brightness": "hud-brightness",
    "73-compact-charging": "activity-charging",
    "74-banner-low-battery": "banner-low-battery",
    "75-compact-meeting": "activity-meeting",
    "76-banner-meeting": "banner-meeting",
    "77-banner-notify": "banner-notify",
    "78-banner-notify-error": "banner-notify-error",
    "79-compact-task": "activity-task",
    "80-compact-progress": "activity-progress",
    "82-banner-dev-server": "banner-dev-server",
    "83-banner-download": "banner-download",
    "84-compact-awake": "activity-keep-awake",
    "85-compact-pomodoro": "activity-pomodoro",
    "86-expanded-shelf-drop": "shelf-drop",
    "88-banner-memory": "banner-memory",
    "89-banner-disk": "banner-disk-full",
    "90-banner-usage-limit": "banner-usage-limit",
}
WINDOW_IMAGES = {
    "40-settings-general": "settings-general",
    "41-settings-island": "settings-island",
    "42-settings-features": "settings-features",
    "43-settings-agentHub": "settings-agent-hub",
    "44-settings-shortcuts": "settings-shortcuts",
    "45-settings-privacy": "settings-privacy",
    "46-settings-about": "settings-about",
    "69-settings-feature-home": "settings-now-playing",
    "70-settings-feature-shelf": "settings-shelf",
    "71-settings-feature-clipboard": "settings-clipboard",
    "72-settings-feature-timers": "settings-timers",
    "73-settings-feature-actions": "settings-quick-actions",
    "74-settings-feature-dev": "settings-developer",
    "75-settings-feature-agents": "settings-feature-agents",
    "76-settings-feature-system": "settings-system",
    "77-settings-feature-levels": "settings-volume-brightness",
    "78-settings-feature-battery": "settings-battery",
    "55-settings-general-dark": "settings-dark-mode",
    "56-uninstall-confirm": "uninstall-confirm",
    "57-uninstall-review": "uninstall-progress",
    "59-settings-gateway": "settings-gateway",
    "68-settings-aiTools": "settings-ai-tools",
    "64-gateway-usage": "gateway-usage",
    "60-tour-1": "tour-welcome",
    "61-tour-2": "tour-choose",
    "62-tour-3": "tour-permissions",
    "63-tour-4": "tour-ready",
    "65-command-bar": "command-bar",
    "66-command-bar-search": "command-bar-search",
    "67-command-bar-convert-dark": "command-bar-convert",
    "81-hub-search": "agents-search",
    "82-hub-project": "agents-project",
    "91-hub-chat-dark": "agents-window-chat",
    "92-hub-automation": "agents-window-automation",
    "93-hub-new-chat": "agents-new-chat",
    "94-hub-chat-notes": "agents-window-notes",
    "95-hub-handoff": "agents-handoff",
    "96-hub-start-dark": "agents-start",
    "97-hub-gateway-chat": "agents-gateway-chat",
    "98-quick-ask-dark": "quick-ask",
    "99-hub-code-diff-dark": "agents-code-diff",
}


def _island_mask(image: Image.Image) -> Image.Image:
    r, g, b = image.convert("RGB").split()
    dark = [c.point(lambda v: 255 if v < 16 else 0) for c in (r, g, b)]
    return ImageChops.multiply(ImageChops.multiply(dark[0], dark[1]), dark[2])


def crop_island(image: Image.Image) -> Image.Image:
    box = _island_mask(image).getbbox()
    if box is None:
        return image
    pad, min_width, min_height = 72, 1040, 250
    left, _, right, bottom = box
    center = (left + right) / 2
    width = max(right - left + 2 * pad, min_width)
    height = max(bottom + pad, min_height)
    x0 = int(max(0, min(image.width - width, center - width / 2)))
    return image.crop((x0, 0, int(min(image.width, x0 + width)), int(min(image.height, height))))


def save_png(image: Image.Image, path: Path) -> None:
    """256-colour PNG: sharp text, gradients dithered, about a third of the full-colour size.

    Median cut keeps gradients smooth but averages away small saturated details (a green status
    dot, the icon's lens), so 16 of the colours are chosen from the image's saturated pixels alone.
    """
    rgb = image.convert("RGB")
    palette = rgb.quantize(240, method=Image.Quantize.MEDIANCUT).getpalette()[: 240 * 3]
    hsv = rgb.convert("HSV")
    saturated = ImageChops.multiply(hsv.getchannel("S").point(lambda v: 255 if v > 110 else 0),
                                    hsv.getchannel("V").point(lambda v: 255 if v > 90 else 0))
    accents = [pixel for pixel, keep in zip(rgb.getdata(), saturated.getdata()) if keep]
    if accents:
        strip = Image.new("RGB", (len(accents), 1))
        strip.putdata(accents)
        palette += strip.quantize(16, method=Image.Quantize.FASTOCTREE).getpalette()[: 16 * 3]
    holder = Image.new("P", (1, 1))
    holder.putpalette(palette + [0] * (768 - len(palette)))
    rgb.quantize(palette=holder, dither=Image.Dither.FLOYDSTEINBERG).save(path, optimize=True)


def make_images(renders: Path) -> None:
    IMAGES.mkdir(parents=True, exist_ok=True)
    missing = []
    for table, transform in ((ISLAND_IMAGES, crop_island), (WINDOW_IMAGES, lambda im: im)):
        for source, name in table.items():
            path = renders / f"{source}.png"
            if not path.exists():
                missing.append(source)
                continue
            save_png(transform(Image.open(path)), IMAGES / f"{name}.png")
    total = sum(p.stat().st_size for p in IMAGES.glob("*.png"))
    print(f"docs/images: {len(list(IMAGES.glob('*.png')))} images, {total / 1_048_576:.1f} MB")
    if missing:
        # Fail, so a stale picture never stays in the guide unnoticed.
        sys.exit("missing renders (run --render-showcase): " + ", ".join(missing))


# ---------------------------------------------------------------------------------------------
# Demo video
# ---------------------------------------------------------------------------------------------

OUT_W, OUT_H, FPS = 1280, 720, 30
GIF_W = 800
TRANSITION = 0.4  # seconds of crossfade between shots

# Positions are in render (canvas) pixels; the canvas is 1720 × 968 with the notch at top centre.
AWAY = (1480, 900)


@dataclass
class Shot:
    render: str                 # showcase render name
    seconds: float
    caption: tuple[str, str]    # (headline, subline); shots with the same caption share it
    zoom: float = 1.0           # 1 = whole canvas; >1 crops closer to the island
    cursor: tuple[int, int] | None = AWAY
    dragging_file: bool = False
    logo: bool = False


INTRO = ("SkyDock", "A free live island for your MacBook notch")
STORY: list[Shot] = [
    Shot("01-idle", 2.0, INTRO, zoom=1.0, cursor=(1180, 620), logo=True),
    Shot("70-peek-media", 1.6, ("Music in the notch", "Artwork, live audio bars and the track at a glance"), zoom=1.33, cursor=(905, 52)),
    Shot("10-expanded-home", 2.0, ("Hover to open", "Controls, today's meetings and reminders in one place"), cursor=(1392, 238)),
    Shot("71-hud-volume", 1.2, ("Volume and brightness, right where you look", "A clean HUD in the notch"), zoom=1.33),
    Shot("76-banner-meeting", 1.6, ("Never miss a meeting", "A heads-up when it starts, with a one-click Join"), zoom=1.33, cursor=(1090, 118)),
    Shot("86-expanded-shelf-drop", 1.3, ("A shelf for your files", "Drop files on the notch, drag them out anywhere, AirDrop in one move"), cursor=(800, 330), dragging_file=True),
    Shot("11-expanded-shelf", 1.5, ("A shelf for your files", "Drop files on the notch, drag them out anywhere, AirDrop in one move"), cursor=(790, 320)),
    Shot("12-expanded-clipboard", 1.6, ("Clipboard history", "Search everything you copied. Marked passwords are skipped."), cursor=(640, 205)),
    Shot("85-compact-pomodoro", 1.2, ("Focus timers", "Countdowns and Pomodoro tick beside the camera"), zoom=1.33),
    Shot("15-expanded-timer", 1.4, ("Focus timers", "Countdowns and Pomodoro tick beside the camera"), cursor=(700, 345)),
    Shot("34-approval", 1.5, ("Your AI agents, in sight", "Approve what they do from the notch, and see what today's work cost"), zoom=1.33),
    Shot("14-expanded-agents", 1.6, ("Your AI agents, in sight", "Approve what they do from the notch, and see what today's work cost"), cursor=(720, 190)),
    Shot("04-banner-command", 1.5, ("Long commands report back", "Exit status and time, the moment your build finishes"), zoom=1.33),
    Shot("82-banner-dev-server", 1.3, ("Built for developers", "Dev servers, ports, SSH hosts and Keep Awake"), zoom=1.33, cursor=(1118, 118)),
    Shot("13-expanded-dev", 1.5, ("Built for developers", "Dev servers, ports, SSH hosts and Keep Awake"), cursor=(560, 230)),
    Shot("16-expanded-system", 1.4, ("Your Mac's vitals", "CPU, memory, network and battery, measured only while you look"), cursor=(1230, 260)),
    Shot("17-expanded-actions", 1.4, ("Quick Actions", "Apps, folders, links, Shortcuts and scripts, one click away"), cursor=(900, 280)),
    Shot("68-command-bar-desktop", 1.4, ("One shortcut for everything", "⌃⌥K: apps, Mac commands, sums and conversions"), cursor=None),
    Shot("69-command-bar-desktop-convert", 1.2, ("One shortcut for everything", "⌃⌥K: apps, Mac commands, sums and conversions"), cursor=None),
    Shot("01-idle", 1.8, ("Free and open source", "Apple silicon and Intel · macOS 13 or later"), zoom=1.0, cursor=None, logo=True),
]


FONTS = {
    "title": ROOT / "Brand" / "fonts" / "InterDisplay-SemiBold.ttf",
    "text": ROOT / "Brand" / "fonts" / "Inter-Medium.ttf",
}


def load_font(size: int, role: str) -> ImageFont.FreeTypeFont:
    """The bundled Inter (SIL OFL, Brand/fonts). Apple's SF fonts may not be used in images or
    videos, so captions never use the system font (see docs/DesignSystem.md)."""
    return ImageFont.truetype(str(FONTS[role]), size)


class Renderer:
    def __init__(self, renders: Path):
        self.renders = renders
        self.cache: dict[str, Image.Image] = {}
        self.title_font = load_font(52, "title")
        self.sub_font = load_font(27, "text")
        self.lockup = Image.open(ROOT / "Brand" / "lockup-dark.png").convert("RGBA")
        self.caption_cache: dict[tuple[str, str], Image.Image] = {}

    def canvas(self, name: str) -> Image.Image:
        if name not in self.cache:
            self.cache[name] = Image.open(self.renders / f"{name}.png").convert("RGB")
        return self.cache[name]

    @staticmethod
    def crop_box(canvas: Image.Image, zoom: float) -> tuple[float, float, float, float]:
        w, h = canvas.width / zoom, canvas.height / zoom
        x0 = (canvas.width - w) / 2
        return (x0, 0.0, x0 + w, h)

    def view(self, name: str, zoom: float) -> Image.Image:
        canvas = self.canvas(name)
        box = self.crop_box(canvas, zoom)
        return canvas.resize((OUT_W, OUT_H), Image.Resampling.LANCZOS, box=box)

    def to_output(self, point: tuple[float, float], zoom: float, canvas: Image.Image) -> tuple[float, float]:
        x0, y0, x1, _ = self.crop_box(canvas, zoom)
        scale = OUT_W / (x1 - x0)
        return ((point[0] - x0) * scale, (point[1] - y0) * scale)

    def caption(self, text: tuple[str, str], logo: bool) -> Image.Image:
        """A transparent overlay with the headline (or the logo) and subline."""
        key = (text[0] + ("#logo" if logo else ""), text[1])
        if key in self.caption_cache:
            return self.caption_cache[key]
        layer = Image.new("RGBA", (OUT_W, OUT_H), (0, 0, 0, 0))
        draw = ImageDraw.Draw(layer)
        top = 500
        if logo:
            lockup = self.lockup.copy()
            lockup.thumbnail((420, 126), Image.Resampling.LANCZOS)
            layer.alpha_composite(lockup, ((OUT_W - lockup.width) // 2, top - 40))
            sub_y = top - 40 + lockup.height + 14
            if text[0] != "SkyDock":
                head_w = draw.textlength(text[0], font=self.sub_font)
                draw.text(((OUT_W - head_w) / 2, sub_y), text[0], font=self.sub_font, fill=(255, 255, 255, 255))
                sub_y += 40
        else:
            head_w = draw.textlength(text[0], font=self.title_font)
            draw.text(((OUT_W - head_w) / 2, top), text[0], font=self.title_font, fill=(255, 255, 255, 255))
            sub_y = top + 72
        sub_w = draw.textlength(text[1], font=self.sub_font)
        draw.text(((OUT_W - sub_w) / 2, sub_y), text[1], font=self.sub_font, fill=(255, 255, 255, 215))
        # A soft shadow keeps white text readable on the lighter parts of the wallpaper.
        shadow = Image.new("RGBA", layer.size, (0, 0, 0, 0))
        shadow.putalpha(layer.getchannel("A").point(lambda a: int(a * 0.35)).filter(ImageFilter.GaussianBlur(10)))
        result = Image.alpha_composite(shadow, layer)
        self.caption_cache[key] = result
        return result

    @staticmethod
    def draw_cursor(frame: Image.Image, at: tuple[float, float], dragging_file: bool, alpha: float = 1.0) -> None:
        """A plain arrow pointer (and a document while dragging)."""
        if alpha <= 0:
            return
        layer = Image.new("RGBA", frame.size, (0, 0, 0, 0))
        draw = ImageDraw.Draw(layer)
        x, y = at
        s = 1.25
        if dragging_file:
            fx, fy = x + 10, y + 14
            draw.rounded_rectangle((fx, fy, fx + 46, fy + 58), radius=6, fill=(255, 255, 255, 235), outline=(0, 0, 0, 90))
            draw.polygon([(fx + 30, fy), (fx + 46, fy + 16), (fx + 30, fy + 16)], fill=(210, 214, 222, 255))
            for i in range(4):
                draw.line((fx + 9, fy + 26 + i * 7, fx + 37 - (i == 3) * 12, fy + 26 + i * 7), fill=(160, 166, 178, 255), width=3)
        arrow = [(0, 0), (0, 22), (5.5, 17), (9.5, 26), (13, 24.5), (9, 15.5), (16, 15.5)]
        points = [(x + px * s, y + py * s) for px, py in arrow]
        shadow = [(px + 1.5, py + 2.5) for px, py in points]
        draw.polygon(shadow, fill=(0, 0, 0, 70))
        draw.polygon(points, fill=(255, 255, 255, 255), outline=(0, 0, 0, 255), width=2)
        if alpha < 1:
            layer.putalpha(layer.getchannel("A").point(lambda a: int(a * alpha)))
        frame.alpha_composite(layer)

    def shot_frame(self, shot: Shot, zoom: float) -> Image.Image:
        return self.view(shot.render, zoom).convert("RGBA")


def ease(t: float) -> float:
    return 0.5 - 0.5 * math.cos(math.pi * max(0.0, min(1.0, t)))


def lerp(a: float, b: float, t: float) -> float:
    return a + (b - a) * t


def _fade(layer: Image.Image, alpha: float) -> Image.Image:
    faded = layer.copy()
    faded.putalpha(layer.getchannel("A").point(lambda a: int(a * alpha)))
    return faded


def compose(renderer: Renderer, index: int, t: float) -> Image.Image:
    """Frame at `t` seconds into shot `index`: a crossfade from the previous shot (zoom, picture,
    caption and pointer all glide), then a still hold, which keeps the video small and crisp."""
    shot = STORY[index]
    previous = STORY[index - 1] if index else None
    mix = ease(t / TRANSITION) if previous and t < TRANSITION else 1.0
    zoom = lerp(previous.zoom, shot.zoom, mix) if previous and mix < 1 else shot.zoom
    frame = renderer.shot_frame(shot, zoom)
    if previous and mix < 1:
        frame = Image.blend(renderer.shot_frame(previous, zoom), frame, mix)

    # The caption crossfades only when its text changes.
    caption = renderer.caption(shot.caption, shot.logo)
    if previous and mix < 1 and (previous.caption, previous.logo) != (shot.caption, shot.logo):
        old = renderer.caption(previous.caption, previous.logo)
        frame.alpha_composite(_fade(old, 1 - mix * 2) if mix < 0.5 else _fade(caption, mix * 2 - 1))
    else:
        frame.alpha_composite(caption)

    # The pointer glides to its new spot (and fades in or out when it appears or leaves).
    here, there = shot.cursor, (previous.cursor if previous else None)
    if here or there:
        start, end = there or here, here or there
        move = ease(t / max(TRANSITION, 0.6)) if previous else 1.0
        point = (lerp(start[0], end[0], move), lerp(start[1], end[1], move))
        alpha = 1.0 if (here and there) else (move if here else 1 - move)
        renderer.draw_cursor(frame, renderer.to_output(point, zoom, renderer.canvas(shot.render)),
                             shot.dragging_file and move > 0.5, alpha)
    return frame.convert("RGB")


def video_frames(renderer: Renderer):
    """Every frame of the MP4, in order."""
    for index, shot in enumerate(STORY):
        for f in range(max(1, round(shot.seconds * FPS))):
            yield compose(renderer, index, f / FPS)


def gif_frames(renderer: Renderer):
    """(frame, milliseconds) for the GIF: one in-between frame per crossfade, then one long frame
    per hold. About 40 frames for the whole story, so the README stays quick to load."""
    for index, shot in enumerate(STORY):
        blend_ms = 0
        if index:
            blend_ms = 120
            yield compose(renderer, index, TRANSITION / 2), blend_ms
        yield compose(renderer, index, TRANSITION), round(shot.seconds * 1000) - blend_ms


def encoder_path() -> Path:
    """The video encoder, compiled once into the repository's ignored .build folder (not a
    shared temporary folder, where another user could plant a binary of the same name)."""
    folder = ROOT / ".build" / "docs-tools"
    folder.mkdir(parents=True, exist_ok=True, mode=0o700)
    binary = folder / "encode-video"
    source = ROOT / "scripts" / "docs" / "encode-video.swift"
    if not binary.exists() or binary.stat().st_mtime < source.stat().st_mtime:
        with tempfile.TemporaryDirectory(dir=folder) as scratch:
            built = Path(scratch) / "encode-video"
            subprocess.run(["swiftc", "-O", str(source), "-o", str(built)], check=True)
            built.replace(binary)
    return binary


def make_video(renders: Path) -> None:
    MEDIA.mkdir(parents=True, exist_ok=True)
    missing = sorted({s.render for s in STORY if not (renders / f"{s.render}.png").exists()})
    if missing:
        sys.exit("missing renders (run --render-showcase): " + ", ".join(missing))
    renderer = Renderer(renders)

    mp4 = MEDIA / "skydock-demo.mp4"
    encoder = subprocess.Popen([str(encoder_path()), str(mp4), str(OUT_W), str(OUT_H), str(FPS)],
                               stdin=subprocess.PIPE)
    for frame in video_frames(renderer):
        encoder.stdin.write(frame.convert("RGBA").tobytes("raw", "BGRA"))
    encoder.stdin.close()
    if encoder.wait() != 0:
        sys.exit("encoding failed")

    # README GIF. One palette for every frame and no dithering, so unchanged areas are identical
    # between frames and the GIF stores only what changed.
    height = round(OUT_H * GIF_W / OUT_W)
    frames, durations = [], []
    for frame, ms in gif_frames(renderer):
        frames.append(frame.resize((GIF_W, height), Image.Resampling.LANCZOS))
        durations.append(ms)
    # The shared palette comes from a mosaic of every frame, so no scene loses its colours.
    tile_w, tile_h, columns = GIF_W // 3, height // 3, 6
    sample = Image.new("RGB", (tile_w * columns, tile_h * math.ceil(len(frames) / columns)))
    for i, frame in enumerate(frames):
        sample.paste(frame.resize((tile_w, tile_h), Image.Resampling.BOX), ((i % columns) * tile_w, (i // columns) * tile_h))
    palette = sample.quantize(255, method=Image.Quantize.MEDIANCUT)
    images = [f.quantize(palette=palette, dither=Image.Dither.NONE) for f in frames]
    gif = MEDIA / "skydock-demo.gif"
    images[0].save(gif, save_all=True, append_images=images[1:], duration=durations, loop=0, optimize=True)

    print(f"{mp4.relative_to(ROOT)}: {mp4.stat().st_size / 1_048_576:.1f} MB, "
          f"{sum(s.seconds for s in STORY):.1f} s")
    print(f"{gif.relative_to(ROOT)}: {gif.stat().st_size / 1_048_576:.1f} MB, {len(images)} frames")


# ---------------------------------------------------------------------------------------------
# README pictures
# ---------------------------------------------------------------------------------------------

README_W = 1680  # shown at 840 pt
# The brand's sky (see Brand/README.md).
SKY = ((0xA8, 0xE0, 0xFF), (0x4B, 0xA3, 0xFF), (0x2C, 0x5B, 0xE6))


def sky(width: int, height: int) -> Image.Image:
    """The brand's sky, Daybreak to Deep Sky, with two rows of clouds along the bottom."""
    column = Image.new("RGB", (1, height))
    for y in range(height):
        t = 2 * y / max(1, height - 1)
        start, end, mix = (SKY[0], SKY[1], t) if t < 1 else (SKY[1], SKY[2], t - 1)
        column.putpixel((0, y), tuple(round(lerp(a, b, mix)) for a, b in zip(start, end)))
    canvas = column.resize((width, height)).convert("RGBA")
    for lift, alpha, phase in ((150, 70, 0.0), (80, 235, 1.7)):
        mask = Image.new("L", (width * 2, height * 2), 0)  # drawn at 2x for smooth edges
        draw = ImageDraw.Draw(mask)
        for i, x in enumerate(range(-100, width + 200, 130)):
            radius = 105 + 38 * math.sin(i * 1.9 + phase)
            center = height - lift + radius + 14 * math.cos(i * 2.3 + phase)
            draw.ellipse([2 * v for v in (x - radius, center - radius, x + radius, center + radius)], fill=alpha)
        layer = Image.new("RGBA", canvas.size, (255, 255, 255, 0))
        layer.putalpha(mask.resize(canvas.size, Image.Resampling.LANCZOS))
        canvas.alpha_composite(layer)
    return canvas


def place(canvas: Image.Image, picture: Image.Image, at: tuple[int, int], width: int, radius: int,
          square_top: bool = False) -> None:
    """Puts a picture on the canvas with rounded corners and a soft shadow."""
    height = round(picture.height * width / picture.width)
    picture = picture.convert("RGB").resize((width, height), Image.Resampling.LANCZOS)
    mask = Image.new("L", (width * 4, height * 4), 0)
    top = -radius * 8 if square_top else 0
    ImageDraw.Draw(mask).rounded_rectangle((0, top, width * 4 - 1, height * 4 - 1), radius=radius * 4, fill=255)
    mask = mask.resize((width, height), Image.Resampling.LANCZOS)
    shade = Image.new("L", canvas.size, 0)
    shade.paste(mask.point(lambda v: v * 95 // 255), (at[0], at[1] + 18))
    shadow = Image.new("RGBA", canvas.size, (8, 18, 60, 0))
    shadow.putalpha(shade.filter(ImageFilter.GaussianBlur(26)))
    canvas.alpha_composite(shadow)
    canvas.paste(picture, at, mask)


def make_readme() -> None:
    """The README's feature pictures. They're built from docs/images, so they follow the app
    whenever those are rendered again."""
    MEDIA.mkdir(parents=True, exist_ok=True)

    def picture(name: str) -> Image.Image:
        return Image.open(IMAGES / f"{name}.png").convert("RGB")

    # An agent asks from the notch, over the chat it's working in.
    agents = sky(README_W, 1180)
    place(agents, picture("agents-window-chat"), (150, 330), 1380, 20)
    place(agents, picture("approval").crop((80, 0, 988, 288)), (386, 0), 908, 48, square_top=True)

    # The Models page (without the sidebar), and Quick Ask answering with those models.
    models = sky(README_W, 1010)
    place(models, picture("settings-gateway").crop((412, 0, 1640, 860)), (70, 80), 1040, 20)
    place(models, picture("quick-ask").crop((124, 101, 1278, 955)), (770, 330), 840, 24)

    for name, canvas in (("readme-agents", agents), ("readme-models", models)):
        path = MEDIA / f"{name}.png"
        save_png(canvas, path)
        print(f"{path.relative_to(ROOT)}: {path.stat().st_size / 1024:.0f} KB")


def main() -> None:
    if sys.argv[1:] == ["readme"]:
        make_readme()
        return
    if len(sys.argv) != 3 or sys.argv[1] not in {"images", "video", "all"}:
        sys.exit(__doc__)
    renders = Path(sys.argv[2]).expanduser().resolve()
    if not renders.is_dir():
        sys.exit(f"no such folder: {renders}")
    if sys.argv[1] in {"images", "all"}:
        make_images(renders)
    if sys.argv[1] == "all":
        make_readme()
    if sys.argv[1] in {"video", "all"}:
        make_video(renders)


if __name__ == "__main__":
    main()
