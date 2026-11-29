#!/usr/bin/env node
// Hermit's pictures, made from its logo (hermit-logo.png beside this file:
// 1024 × 1024, the red pixel-art hermit crab on transparency):
//
//   App/Assets.xcassets/AppIcon.appiconset/AppIcon.png   the iOS app icon
//   Mac/Assets.xcassets/AppIcon.appiconset/icon-*.png    the Mac app's sizes
//   Sources/HappyUI/Resources/Images/logo-black.png      the mark, a template image
//   Sources/HappyUI/Resources/Images/logotype-*.png      the HERMIT wordmark
//
// and the Android app's, under packages/happy-android/app/src/main/res, at
// each density (mdpi to xxxhdpi):
//
//   mipmap-*/ic_launcher_{foreground,background,monochrome}.png   the adaptive launcher icon's layers
//   drawable-*/notification_icon.png                              a notification's small icon, white
//   drawable-*/happy_logo.png                                     the mark beside an avatar, a template image
//   drawable-*/logotype_{dark,light}.png                          the HERMIT wordmark
//   drawable-nodpi/logo_black.png                                 the mark, a template image
//
// They keep upstream's file names and pixel sizes, so no code or asset
// catalog changes. Run from anywhere, after the logo changes:
//
//   node packages/happy-ios/scripts/hermit/make-brand-art.mjs [logo.png]
//
// Node 18+, no packages. Scaling is nearest-neighbour only: an icon can't
// be transparent, so the mark sits on a flat ground, and its pixel edges
// stay hard at every size.

import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { deflateSync, inflateSync } from 'node:zlib';

const here = dirname(fileURLToPath(import.meta.url));
const root = resolve(here, '../..');
const repository = resolve(root, '../..');
const android = join(repository, 'packages/happy-android/app/src/main/res');
const logoPath = process.argv[2] ? resolve(process.argv[2]) : join(here, 'hermit-logo.png');

/** The icon's ground: near-black, the strongest contrast the red has. */
const GROUND = [0x10, 0x10, 0x14];
/** The mark's widest side, as a share of the icon: padding all round, inside iOS's rounded mask. */
const ICON_FILL = 0.64;
/**
 * An Android adaptive icon's layers are 108 dp squares of which a launcher
 * shows the middle 72 dp at most, under its own mask; only a 66 dp circle is
 * never cut. The mark takes ICON_FILL of what shows, as on iOS, which keeps
 * it inside that circle.
 */
const ADAPTIVE_SHOWN = 72 / 108;
/** The mark's widest side in a notification's 24 dp small icon: the padding upstream's has. */
const NOTIFICATION_FILL = 0.8;
/** Android's densities, as multiples of mdpi, and upstream's logotype size at each. */
const DENSITIES = [
    ['mdpi', 1, [300, 80]], ['hdpi', 1.5, [450, 120]], ['xhdpi', 2, [600, 160]], ['xxhdpi', 3, [900, 240]], ['xxxhdpi', 4, [1200, 319]],
];
/** The wordmark's inks, upstream's: dark on light grounds, white on dark. */
const INK_DARK = [24, 23, 28];
const INK_LIGHT = [255, 255, 255];

// MARK: PNG, 8-bit RGB or RGBA, not interlaced

function crc32(bytes) {
    let c, crc = 0xffffffff;
    for (let n = 0; n < bytes.length; n++) {
        c = (crc ^ bytes[n]) & 0xff;
        for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
        crc = (crc >>> 8) ^ c;
    }
    return (crc ^ 0xffffffff) >>> 0;
}

/** `{ width, height, data }` with `data` RGBA, row by row. */
function decode(file) {
    const bytes = readFileSync(file);
    if (bytes.readUInt32BE(0) !== 0x89504e47) throw new Error(`${file} is not a PNG`);
    let offset = 8, width = 0, height = 0, channels = 0;
    const idat = [];
    while (offset < bytes.length) {
        const length = bytes.readUInt32BE(offset), type = bytes.toString('latin1', offset + 4, offset + 8);
        const chunk = bytes.subarray(offset + 8, offset + 8 + length);
        if (type === 'IHDR') {
            width = chunk.readUInt32BE(0); height = chunk.readUInt32BE(4);
            const depth = chunk[8], color = chunk[9], interlace = chunk[12];
            if (depth !== 8 || (color !== 6 && color !== 2) || interlace !== 0) throw new Error(`${file}: only 8-bit RGB(A), not interlaced`);
            channels = color === 6 ? 4 : 3;
        } else if (type === 'IDAT') idat.push(chunk);
        offset += 12 + length;
    }
    const raw = inflateSync(Buffer.concat(idat)), stride = width * channels;
    const data = new Uint8Array(width * height * 4);
    let previous = new Uint8Array(stride);
    for (let y = 0; y < height; y++) {
        const filter = raw[y * (stride + 1)], line = Uint8Array.from(raw.subarray(y * (stride + 1) + 1, (y + 1) * (stride + 1)));
        for (let x = 0; x < stride; x++) {
            const a = x >= channels ? line[x - channels] : 0, b = previous[x], c = x >= channels ? previous[x - channels] : 0;
            let predicted = 0;
            if (filter === 1) predicted = a;
            else if (filter === 2) predicted = b;
            else if (filter === 3) predicted = (a + b) >> 1;
            else if (filter === 4) {
                const p = a + b - c, pa = Math.abs(p - a), pb = Math.abs(p - b), pc = Math.abs(p - c);
                predicted = pa <= pb && pa <= pc ? a : pb <= pc ? b : c;
            }
            line[x] = (line[x] + predicted) & 0xff;
        }
        for (let x = 0; x < width; x++) {
            const from = x * channels, to = (y * width + x) * 4;
            data[to] = line[from]; data[to + 1] = line[from + 1]; data[to + 2] = line[from + 2];
            data[to + 3] = channels === 4 ? line[from + 3] : 255;
        }
        previous = line;
    }
    return { width, height, data };
}

/** Writes `image` (RGBA) as a PNG, without the alpha channel when `opaque`. */
function encode(file, image, { opaque = false } = {}) {
    const { width, height, data } = image, channels = opaque ? 3 : 4;
    const raw = Buffer.alloc(height * (width * channels + 1));
    for (let y = 0; y < height; y++) {
        let to = y * (width * channels + 1) + 1;
        for (let x = 0; x < width; x++) {
            const from = (y * width + x) * 4;
            raw[to++] = data[from]; raw[to++] = data[from + 1]; raw[to++] = data[from + 2];
            if (!opaque) raw[to++] = data[from + 3];
        }
    }
    const chunk = (type, body) => {
        const out = Buffer.alloc(12 + body.length);
        out.writeUInt32BE(body.length, 0); out.write(type, 4, 'latin1'); body.copy(out, 8);
        out.writeUInt32BE(crc32(out.subarray(4, 8 + body.length)), 8 + body.length);
        return out;
    };
    const header = Buffer.alloc(13);
    header.writeUInt32BE(width, 0); header.writeUInt32BE(height, 4);
    header[8] = 8; header[9] = opaque ? 2 : 6;
    writeFileSync(file, Buffer.concat([
        Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
        chunk('IHDR', header), chunk('IDAT', deflateSync(raw, { level: 9 })), chunk('IEND', Buffer.alloc(0)),
    ]));
    console.log(`${relative(repository, file)}  ${width} × ${height}`);
}

// MARK: Drawing

function canvas(width, height, [r, g, b] = [0, 0, 0], alpha = 0) {
    const data = new Uint8Array(width * height * 4);
    for (let i = 0; i < data.length; i += 4) { data[i] = r; data[i + 1] = g; data[i + 2] = b; data[i + 3] = alpha; }
    return { width, height, data };
}

/** The box of everything in `image` that isn't transparent. */
function inkBox(image) {
    let left = image.width, top = image.height, right = -1, bottom = -1;
    for (let y = 0; y < image.height; y++) for (let x = 0; x < image.width; x++) {
        if (image.data[(y * image.width + x) * 4 + 3] < 128) continue;
        left = Math.min(left, x); right = Math.max(right, x); top = Math.min(top, y); bottom = Math.max(bottom, y);
    }
    return { x: left, y: top, width: right - left + 1, height: bottom - top + 1 };
}

/**
 * `source`'s `box`, scaled to `width` × `height` by nearest neighbour and
 * put on `target` at (`x`, `y`): a pixel is the source's or it isn't, never
 * a blend. `ink` recolours it.
 */
function stamp(target, source, box, x, y, width, height, ink) {
    for (let row = 0; row < height; row++) for (let column = 0; column < width; column++) {
        const sx = box.x + Math.min(box.width - 1, Math.floor((column + 0.5) * box.width / width));
        const sy = box.y + Math.min(box.height - 1, Math.floor((row + 0.5) * box.height / height));
        const from = (sy * source.width + sx) * 4;
        if (source.data[from + 3] < 128) continue;
        const to = ((y + row) * target.width + x + column) * 4;
        target.data[to] = ink ? ink[0] : source.data[from];
        target.data[to + 1] = ink ? ink[1] : source.data[from + 1];
        target.data[to + 2] = ink ? ink[2] : source.data[from + 2];
        target.data[to + 3] = 255;
    }
}

/** The app icon at `size`: the mark, centred on the ground. */
function icon(logo, size) {
    const box = inkBox(logo), image = canvas(size, size, GROUND, 255);
    const scale = size * ICON_FILL / Math.max(box.width, box.height);
    const width = Math.max(1, Math.round(box.width * scale)), height = Math.max(1, Math.round(box.height * scale));
    stamp(image, logo, box, Math.round((size - width) / 2), Math.round((size - height) / 2), width, height);
    return image;
}

/**
 * The mark alone on a transparent `size` square, centred, its widest side
 * `fill` of the square. `ink` recolours it: a template image, or a layer
 * that is read by its alpha only.
 */
function markOn(logo, size, fill, ink) {
    const box = inkBox(logo), image = canvas(size, size);
    const scale = size * fill / Math.max(box.width, box.height);
    const width = Math.max(1, Math.round(box.width * scale)), height = Math.max(1, Math.round(box.height * scale));
    stamp(image, logo, box, Math.round((size - width) / 2), Math.round((size - height) / 2), width, height, ink);
    return image;
}

/** HERMIT in the logo's own manner: square pixels, seven tall. */
const LETTERS = {
    H: ['#...#', '#...#', '#...#', '#####', '#...#', '#...#', '#...#'],
    E: ['#####', '#....', '#....', '####.', '#....', '#....', '#####'],
    R: ['####.', '#...#', '#...#', '####.', '#.#..', '#..#.', '#...#'],
    M: ['#...#', '##.##', '#.#.#', '#.#.#', '#...#', '#...#', '#...#'],
    I: ['###', '.#.', '.#.', '.#.', '.#.', '.#.', '###'],
    T: ['#####', '..#..', '..#..', '..#..', '..#..', '..#..', '..#..'],
};

/** The wordmark on a transparent `width` × `height`, as wide as whole pixels allow, centred. */
function wordmark(width, height, ink) {
    const word = [...'HERMIT'].map((letter) => LETTERS[letter]);
    const columns = word.reduce((sum, rows) => sum + rows[0].length, 0) + word.length - 1;
    const unit = Math.floor(Math.min(width / columns, height / 7));
    const image = canvas(width, height);
    let x = Math.floor((width - columns * unit) / 2);
    const y = Math.floor((height - 7 * unit) / 2);
    for (const rows of word) {
        rows.forEach((row, r) => [...row].forEach((cell, c) => {
            if (cell !== '#') return;
            for (let py = 0; py < unit; py++) for (let px = 0; px < unit; px++) {
                const to = ((y + r * unit + py) * width + x + c * unit + px) * 4;
                image.data[to] = ink[0]; image.data[to + 1] = ink[1]; image.data[to + 2] = ink[2]; image.data[to + 3] = 255;
            }
        }));
        x += (rows[0].length + 1) * unit;
    }
    return image;
}

// MARK: The files

const logo = decode(logoPath);
if (logo.width !== logo.height) throw new Error('the logo must be square');

encode(join(root, 'App/Assets.xcassets/AppIcon.appiconset/AppIcon.png'), icon(logo, 1024), { opaque: true });
for (const size of [16, 32, 64, 128, 256, 512, 1024]) {
    encode(join(root, `Mac/Assets.xcassets/AppIcon.appiconset/icon-${size}.png`), icon(logo, size), { opaque: true });
}

// The mark alone, black on transparency, where it stands in the logo: the app tints it.
const mark = canvas(1024, 1024);
stamp(mark, logo, { x: 0, y: 0, width: logo.width, height: logo.height }, 0, 0, 1024, 1024, [0, 0, 0]);
encode(join(root, 'Sources/HappyUI/Resources/Images/logo-black.png'), mark);

// Upstream's logotype sizes: 1965 × 523 and its @2x and @3x.
for (const [suffix, scale] of [['', 1], ['@2x', 2], ['@3x', 3]]) {
    encode(join(root, `Sources/HappyUI/Resources/Images/logotype-dark${suffix}.png`), wordmark(1965 * scale, 523 * scale, INK_DARK));
    encode(join(root, `Sources/HappyUI/Resources/Images/logotype-light${suffix}.png`), wordmark(1965 * scale, 523 * scale, INK_LIGHT));
}

// MARK: The Android app's files

for (const [density, scale, [logotypeWidth, logotypeHeight]] of DENSITIES) {
    // The launcher icon: the mark in its own red over the flat ground, and its silhouette for a themed icon.
    const layer = 108 * scale;
    encode(join(android, `mipmap-${density}/ic_launcher_background.png`), canvas(layer, layer, GROUND, 255), { opaque: true });
    encode(join(android, `mipmap-${density}/ic_launcher_foreground.png`), markOn(logo, layer, ICON_FILL * ADAPTIVE_SHOWN));
    encode(join(android, `mipmap-${density}/ic_launcher_monochrome.png`), markOn(logo, layer, ICON_FILL * ADAPTIVE_SHOWN, INK_LIGHT));
    // The system draws a small icon from its alpha; the app tints the mark beside an avatar.
    encode(join(android, `drawable-${density}/notification_icon.png`), markOn(logo, 24 * scale, NOTIFICATION_FILL, INK_LIGHT));
    encode(join(android, `drawable-${density}/happy_logo.png`), markOn(logo, Math.round(19 * scale), 1, [0, 0, 0]));
    encode(join(android, `drawable-${density}/logotype_dark.png`), wordmark(logotypeWidth, logotypeHeight, INK_DARK));
    encode(join(android, `drawable-${density}/logotype_light.png`), wordmark(logotypeWidth, logotypeHeight, INK_LIGHT));
}
encode(join(android, 'drawable-nodpi/logo_black.png'), mark);
