#!/usr/bin/env python3
"""Writes the pictures of Petal that petal.codes shows (site/assets/*.webp).

Every one is a real view of Petal, drawn off-screen by `Petal --snapshot` with made-up content. This cuts each to
what the page shows, takes off the soft shadow (the page draws its own, so a view lines up with the text beside it)
and writes WebP. The dock's buttons (dock-*.webp) are drawn glass and are not remade here.

    PETAL_SNAPSHOT_SITE=1 <a built Petal> --snapshot <folder>
    python3 brand/site-views.py <folder>

It needs Pillow and the headless Chromium used by og.sh. Run it again when a view changes; the names here are the
names index.html and landing.js use.
"""
import os
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

from PIL import Image, ImageChops, ImageDraw

HERE = Path(__file__).resolve().parent
OUT = HERE.parent / 'site' / 'assets'

# name: (snapshot, box or None, width written). A box is in the snapshot's own pixels, 3 to a point.
VIEWS = {
    'hero-dentist': ('note-folded', None, 520),
    'person': ('note-person', (0, 0, 2460, 1330), 1500),
    'viewer': ('viewer-pdf', None, 1900),
    'window-grid': ('notes-window-grid', (0, 0, 3840, 1935), 1900),
    'helper-ink': ('helper-ink', None, 960),
    'helper-watcher': ('helper-watcher', (640, 0, 2000, 1200), 860),
    'helper-code-front': ('helper-code', (50, 40, 1250, 1180), 900),
}

# Petal's cards are glass, so they get the dark ground they have over a window: name: (snapshot, width, corner).
CARDS = {
    'card-use': ('card-ask-computer', 880, 66),
    'preview-music': ('preview-music', 900, 66),
}
GROUND = (32, 32, 32, 255)


def trimmed(picture):
    """The view without its shadow (black, mostly clear pixels), cut to what is left."""
    red, green, blue, alpha = picture.split()
    lightest = ImageChops.lighter(ImageChops.lighter(red, green), blue)
    shadow = ImageChops.multiply(lightest.point(lambda v: 255 if v < 48 else 0), alpha.point(lambda v: 255 if v < 120 else 0))
    picture.putalpha(ImageChops.subtract(alpha, shadow))
    return picture.crop(picture.getchannel('A').getbbox())


def carded(picture, corner):
    """The card without its shadow, on its dark ground, with its own corners."""
    picture = picture.crop(picture.getchannel('A').point(lambda v: 255 if v > 200 else 0).getbbox())
    ground = Image.new('RGBA', picture.size, GROUND)
    ground.alpha_composite(picture)
    mask = Image.new('L', picture.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, picture.width - 1, picture.height - 1), corner, fill=255)
    ground.putalpha(mask)
    return ground


def sentence(source):
    """The page a note is stuck to is drawn by sentence.html; only the paper comes from Petal."""
    chrome = os.environ.get('CHROME_HEADLESS') or next(
        (Path.home() / 'Library/Caches/ms-playwright').glob(
            'chromium_headless_shell-*/chrome-headless-shell-mac-*/chrome-headless-shell'))
    with TemporaryDirectory() as tmp:
        folder = Path(tmp)
        (folder / 'assets').symlink_to(OUT)
        (folder / 'scene.html').write_bytes((HERE / 'sentence.html').read_bytes())
        trimmed(Image.open(source).convert('RGBA')).save(folder / 'paper.png')
        png = folder / 'scene.png'
        subprocess.run([chrome, '--headless', '--disable-gpu', '--hide-scrollbars',
                        '--user-data-dir=' + tmp, '--allow-file-access-from-files',
                        '--default-background-color=00000000', '--force-device-scale-factor=2',
                        '--window-size=620,350', '--virtual-time-budget=3000',
                        f'--screenshot={png}', (folder / 'scene.html').as_uri()], check=True)
        return Image.open(png).convert('RGBA')


def write(name, picture, width):
    if width < picture.width:
        picture = picture.resize((width, round(picture.height * width / picture.width)), Image.LANCZOS)
    file = OUT / f'{name}.webp'
    picture.save(file, 'WEBP', quality=86, method=6)
    print(f'{file.name} {picture.width}x{picture.height} {file.stat().st_size // 1024} KB')


def main():
    if len(sys.argv) != 2 or not (Path(sys.argv[1]) / 'note-folded.png').is_file():
        sys.exit(__doc__)
    source = Path(sys.argv[1])
    write('sentence', sentence(source / 'note-sentence.png'), 1240)
    for name, (view, box, width) in VIEWS.items():
        picture = Image.open(source / f'{view}.png').convert('RGBA')
        write(name, trimmed(picture.crop(box) if box else picture), width)
    for name, (view, width, corner) in CARDS.items():
        write(name, carded(Image.open(source / f'{view}.png').convert('RGBA'), corner), width)


if __name__ == '__main__':
    main()
