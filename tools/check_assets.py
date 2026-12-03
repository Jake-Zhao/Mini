#!/usr/bin/env python3
"""Check the shipped cockpit assets, or verify the original art separately."""
import argparse
import hashlib
import json
from pathlib import Path
import struct

ROOT = Path(__file__).resolve().parents[1]
MASTERS = {
    'Source/Vehicle/car_master.png': ('ca8006f4efe1ab3a0f40a4a72a7161eb0ef1744374dc2589756f6dc32aabc9ee', (2172, 724)),
    'Source/Vehicle/rear_original.png': ('0377d987c9a3c66ed1b040e5b60ed96affcc4edaf8c650303698aa1c59e723d5', (676, 451)),
    'Reference/APPROVED.png': ('da8498daf0c5effce4c5654e34cec7de95c4b85af62f8a7eb25af608c276deed', (1774, 887)),
}
FONT_FILES = {
    'BarlowCondensed-SemiBold.ttf': '7b619d14bc2327509a9ef32b0890f709626f7ecc9ff61191c2a4314c5499d2d9',
    'ChakraPetch-SemiBold.ttf': '45264de3204ddbd5fb3e14a2402acd5c630d16650ae5fc221d2c52da46a6734b',
    'BarlowCondensed-OFL.txt': '186d750eb496a4c17a76385f82be6aea2ac1cf2de074a811d63786cf374ea73f',
    'ChakraPetch-OFL.txt': '13831d02389d917d22fcfa6c79f98f8acbf61d230add0e73a4d4dc5f3bfb9e56',
}
APP_FONTS = {f'Fonts/{name}' for name in FONT_FILES if name.endswith('.ttf')}
LANDSCAPE_LOOPS = ('bg_eu_idle.mp4', 'bg_eu_rush.mp4')
LANDSCAPE_STILL = 'bg_eu_still.jpg'
PORTRAIT_LOOP = 'portrait_bg_eu.mp4'
PORTRAIT_STILL = 'portrait_bg_eu_still.jpg'
COPIED_RESOURCES = {
    'Video': set(LANDSCAPE_LOOPS) | {LANDSCAPE_STILL},
    'VideoPortrait': {PORTRAIT_LOOP, PORTRAIT_STILL},
    'Fonts': set(FONT_FILES) | {'README.md'},
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha256(path):
    with path.open('rb') as data:
        return hashlib.file_digest(data, 'sha256').hexdigest()


def check_files(directory, expected):
    entries = {path.name for path in directory.iterdir() if path.name != '.DS_Store'}
    missing = sorted(expected - entries)
    unexpected = sorted(entries - expected)
    require(not missing and not unexpected, f'{directory}: missing {missing}; unexpected {unexpected}')
    for name in expected:
        require((directory / name).is_file(), f'{directory / name}: expected a file')


def check_sources():
    from PIL import Image

    for name, (digest, dimensions) in MASTERS.items():
        path = ROOT / name
        require(path.is_file(), f'Missing master {name}. See Source/Vehicle/README.md.')
        require(sha256(path) == digest, f'Unexpected master contents: {name}')
        with Image.open(path) as image:
            require(image.format == 'PNG' and image.size == dimensions, f'Wrong source dimensions or format: {name}')
            if name.endswith('car_master.png'):
                require(image.mode == 'RGBA' and image.getchannel('A').getextrema() == (0, 255),
                        'Car master is missing its original transparency')
        print('SOURCE OK', name)


def check_video(path, *, portrait):
    import av

    try:
        with av.open(path) as movie:
            require('mp4' in movie.format.name.split(',') and
                    movie.metadata.get('major_brand', '').startswith(('iso', 'mp4')),
                    f'{path.name}: expected an MP4 container')
            require(len(movie.streams.video) == 1 and (movie.duration or 0) > 0,
                    f'{path.name}: expected one video track and a positive duration')
            stream = movie.streams.video[0]
            width, height = stream.width, stream.height
            require(width > 0 and height > 0 and (width * 16 == height * 9 if portrait else width > height),
                    f'{path.name}: expected {"9:16 portrait" if portrait else "landscape"} dimensions')
            require(stream.codec_context.name == 'h264' and stream.sample_aspect_ratio in (None, 1),
                    f'{path.name}: expected H.264 with square pixels')
            stream.codec_context.options = {'err_detect': 'explode'}
            frames = 0
            for frame in movie.decode(stream):
                require(not frame.is_corrupt and frame.rotation == 0 and (frame.width, frame.height) == (width, height),
                        f'{path.name}: corrupt, rotated or resized frame {frames + 1}')
                frames += 1
            require(frames > 1 and (stream.frames == 0 or frames == stream.frames),
                    f'{path.name}: decoded {frames} frames; stream reports {stream.frames}')
    except av.FFmpegError as error:
        raise ValueError(f'{path.name}: video decode failed: {error}') from error
    print('VIDEO OK', path.name, f'{width}x{height}', f'{frames} frames')
    return width, height


def check_still(path, video_size):
    from PIL import Image

    video_width, video_height = video_size
    with Image.open(path) as image:
        image.load()
        require(image.format == 'JPEG' and image.mode == 'RGB' and image.getexif().get(274, 1) == 1,
                f'{path.name}: expected a decoded, upright RGB JPEG')
        expected_height = image.width * video_height / video_width
        require(abs(image.height - expected_height) <= 1, f'{path.name}: still does not match the video aspect ratio')
        require(any(high > 0 for _, high in image.getextrema()), f'{path.name}: blank video still')
        print('STILL OK', path.name, f'{image.width}x{image.height}')


def check_icons():
    from PIL import Image

    catalog = ROOT / 'App/Assets.xcassets'
    icons = catalog / 'AppIcon.appiconset'
    leftovers = {p.name for p in catalog.iterdir()} - {'Contents.json', icons.name, '.DS_Store'}
    require(not leftovers, f'Unreferenced catalog entries: {sorted(leftovers)}')
    require((catalog / 'Contents.json').is_file(), 'Missing asset catalog Contents.json')
    metadata = json.loads((icons / 'Contents.json').read_text(encoding='utf-8'))
    expected = {('iphone', f'{points}x{points}', f'{scale}x') for points in (20, 29, 40, 60) for scale in (2, 3)}
    expected.add(('ios-marketing', '1024x1024', '1x'))
    slots = [(item['idiom'], item['size'], item['scale']) for item in metadata['images']]
    require(len(slots) == len(expected) and set(slots) == expected, 'AppIcon slots are incomplete or duplicated')
    names = {item['filename'] for item in metadata['images']}
    require(len(names) == len(slots), 'AppIcon filenames must be unique')
    check_files(icons, names | {'Contents.json'})
    for item in metadata['images']:
        pixels = int(item['size'].split('x')[0]) * int(item['scale'].rstrip('x'))
        with Image.open(icons / item['filename']) as image:
            image.load()
            require(image.format == 'PNG' and image.size == (pixels, pixels) and image.mode == 'RGB',
                    f'{item["filename"]}: expected an opaque {pixels}×{pixels} PNG')
    print('APP ICON OK', len(slots), 'asset catalog slots')


def check_runtime():
    assets = ROOT / 'BundledAssets'
    for directory, names in COPIED_RESOURCES.items():
        check_files(assets / directory, names)
    require(not (assets / 'Pure').exists(), 'Retired bitmap glyph assets are still present')
    idle_size, rush_size = (check_video(assets / 'Video' / name, portrait=False) for name in LANDSCAPE_LOOPS)
    require(idle_size == rush_size, 'Europe landscape loops have different dimensions')
    portrait_size = check_video(assets / 'VideoPortrait' / PORTRAIT_LOOP, portrait=True)
    check_still(assets / 'Video' / LANDSCAPE_STILL, idle_size)
    check_still(assets / 'VideoPortrait' / PORTRAIT_STILL, portrait_size)
    for name, digest in FONT_FILES.items():
        require(sha256(assets / 'Fonts' / name) == digest, f'Unexpected approved font or license contents: {name}')
    print('FONTS OK', len(APP_FONTS), 'approved TTFs with original OFL notices')
    check_icons()


def check_legacy_art():
    """Validate offline art regenerated for the retired Metal renderer."""
    from PIL import Image
    import numpy as np

    resources = ROOT / 'Resources'
    names = {
        'asphalt_color', 'asphalt_surface', 'binary_glyphs', 'brake_emission', 'brake_halo',
        'car_body', 'car_cruise', 'car_brake', 'car_wake', 'concrete_color', 'concrete_surface',
        'contact_shadow', 'flow_noise', 'glyph_atlas',
    }
    manifest = json.loads((resources / 'Config/assets.json').read_text(encoding='utf-8'))
    require(len(manifest) == len(names) and {item['name'] for item in manifest} == names,
            'Legacy texture manifest does not contain the 14 expected maps')
    for item in manifest:
        name = item['name']
        data = (resources / item['runtime']).read_bytes()
        require(len(data) >= 12, f'Truncated JTX header: {name}')
        magic, width, height = struct.unpack('<4sII', data[:12])
        require(magic in (b'JTX1', b'JTX2') and [width, height] == item['size'] and
                len(data) == 12 + width * height * (8 if magic == b'JTX2' else 4), f'Invalid JTX: {name}')
        if magic == b'JTX2':
            rgba = np.frombuffer(data, offset=12, dtype='<f2').astype('float32').reshape(height, width, 4)
            require(np.isfinite(rgba).all() and rgba.min() >= -.001 and rgba.max() <= 1.01 and
                    np.all(rgba[:, :, :3] <= rgba[:, :, 3:4] + .003), f'Invalid premultiplied RGB: {name}')
        with Image.open(resources / item['png']) as image:
            require(image.size == (width, height), f'Legacy PNG and JTX size mismatch: {name}')

    layers = []
    for name in ('car_cruise', 'car_brake', 'brake_emission', 'car_wake'):
        with Image.open(resources / f'Art/{name}.png') as image:
            layers.append(np.asarray(image.convert('RGBA')))
    off, on, emission, wake = layers
    require(off.shape == on.shape == emission.shape == wake.shape, 'Legacy vehicle layers differ in size')
    require(np.array_equal(off[..., 3], on[..., 3]), 'Legacy car silhouette changes between states')
    changed = np.any(off[..., :3] != on[..., :3], axis=2)
    require(np.any(changed) and not np.any(changed & (emission[..., 3] == 0)), 'Legacy brake changes outside tail lamps or no change')
    require(np.count_nonzero(wake[..., 3] > 5) > 500, 'Legacy water wake missing')
    glyphs = json.loads((resources / 'Config/glyphs.json').read_text(encoding='utf-8'))
    require(set(glyphs) == set('0123456789DNPR-'), 'Legacy atlas glyph count mismatch')
    for name, glyph in glyphs.items():
        x, y, width, height = glyph['uv']
        require(x >= 0 and y >= 0 and width > 0 and height > 0 and x + width <= 1.00001 and y + height <= 1.00001
                and glyph['width'] > 0 and glyph['advance'] > 0, f'Invalid legacy atlas region: {name}')
    print('LEGACY ART OK', len(manifest), 'textures, matching vehicle silhouettes and', len(glyphs), 'glyphs')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--sources-only', action='store_true', help='Verify only the immutable art masters')
    mode.add_argument('--legacy-art', action='store_true', help='Verify art masters and explicitly regenerated historical JTX art')
    args = parser.parse_args()
    try:
        if args.sources_only or args.legacy_art:
            check_sources()
            if args.legacy_art:
                check_legacy_art()
        else:
            check_runtime()
    except (ImportError, KeyError, OSError, RuntimeError, TypeError, ValueError) as error:
        parser.exit(1, f'Asset check failed: {error}\n')


if __name__ == '__main__':
    main()
