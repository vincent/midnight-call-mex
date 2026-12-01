// Pixel-exact indexed-palette canvas + PNG writer + 3x5 label font.
// Every art pixel is a palette index, so palette compliance is guaranteed by construction.
import fs from 'node:fs';
import zlib from 'node:zlib';

export const _ = -1; // transparent

// ---------------------------------------------------------------- palette (32)
export const HEX = [
  // 0-4 ink + asphalt
  '14161c', '23262e', '2f333c', '3d424c', '555b66',
  // 5-8 concrete + metal
  '737a85', '959ca6', 'bfc4c9', 'ebe8e0',
  // 9-13 terracotta
  '4a2522', '6e3a2e', '924f3a', 'b56c4b', 'd4946a',
  // 14-17 slate teal
  '1e3a42', '2c5459', '3f7470', '66998c',
  // 18-22 vegetation
  '1b3324', '2a4d2e', '3f6e37', '6a9442', 'a3b956',
  // 23-26 warm accent
  '7a2430', 'c8423b', 'e8803a', 'f2c14e',
  // 27-29 earth + cobble
  '5a4a3c', '7d6a54', 'a38c6c',
  // 30-31 pop accent
  'd65b8f', '4f7fc2',
];
export const RGB = HEX.map(h => [0, 2, 4].map(i => parseInt(h.slice(i, i + 2), 16)));
export const RAMPS = [
  ['INK + ASPHALT', [0, 1, 2, 3, 4]],
  ['CONCRETE + METAL', [5, 6, 7, 8]],
  ['TERRACOTTA', [9, 10, 11, 12, 13]],
  ['SLATE TEAL', [14, 15, 16, 17]],
  ['VEGETATION', [18, 19, 20, 21, 22]],
  ['WARM ACCENT', [23, 24, 25, 26]],
  ['EARTH + COBBLE', [27, 28, 29]],
  ['POP ACCENT', [30, 31]],
];
// one step darker / lighter inside the same ramp (used for all shadows & highlights)
export const DARK = [0, 0, 1, 2, 3, 4, 5, 6, 7, 0, 9, 10, 11, 12, 0, 14, 15, 16, 0, 18, 19, 20, 21, 9, 23, 24, 25, 9, 27, 28, 23, 14];
export const LIGHT = [1, 2, 3, 4, 5, 6, 7, 8, 8, 10, 11, 12, 13, 13, 15, 16, 17, 17, 19, 20, 21, 22, 22, 24, 25, 26, 26, 28, 29, 29, 30, 31];

// ---------------------------------------------------------------- rng
export function rng(seed) {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}
export function hash2(x, y, s) {
  let h = (Math.imul(x, 374761393) + Math.imul(y, 668265263) + Math.imul(s, 1442695041)) >>> 0;
  h = Math.imul(h ^ (h >>> 13), 1274126177) >>> 0;
  return ((h ^ (h >>> 16)) >>> 0) / 4294967296;
}
export const mod = (a, n) => ((a % n) + n) % n;

// ---------------------------------------------------------------- indexed canvas
export class Cv {
  constructor(w, h, fill = _) { this.w = w; this.h = h; this.d = new Int16Array(w * h).fill(fill); }
  in(x, y) { return x >= 0 && y >= 0 && x < this.w && y < this.h; }
  get(x, y) { return this.in(x, y) ? this.d[y * this.w + x] : _; }
  set(x, y, c) { if (c !== _ && c !== undefined && this.in(x, y)) this.d[y * this.w + x] = c; }
  rect(x, y, w, h, c) { for (let j = 0; j < h; j++) for (let i = 0; i < w; i++) this.set(x + i, y + j, c); }
  blit(s, x, y) { for (let j = 0; j < s.h; j++) for (let i = 0; i < s.w; i++) this.set(x + i, y + j, s.d[j * s.w + i]); }
  darken(x, y) { const c = this.get(x, y); if (c !== _) this.set(x, y, DARK[c]); }
  clone() { const c = new Cv(this.w, this.h); c.d.set(this.d); return c; }
  map(f) { const c = this.clone(); for (let i = 0; i < c.d.length; i++) if (c.d[i] !== _) c.d[i] = f(c.d[i]); return c; }
  colors() { return new Set([...this.d].filter(v => v !== _)); }
}

// ASCII sprite: '.' = transparent, base-32 digit = palette index (0-9, a-v)
export function sprite(rows) {
  const c = new Cv(rows[0].length, rows.length);
  rows.forEach((r, j) => [...r].forEach((ch, i) => {
    if (ch === '.') return;
    const v = parseInt(ch, 32);
    if (Number.isNaN(v) || v > 31) throw new Error(`bad sprite char ${ch}`);
    c.set(i, j, v);
  }));
  return c;
}

// quarter turns clockwise
export function rot(c, k) {
  let r = c;
  for (let n = 0; n < mod(k, 4); n++) {
    const o = new Cv(r.h, r.w);
    for (let y = 0; y < r.h; y++) for (let x = 0; x < r.w; x++) o.set(r.h - 1 - y, x, r.get(x, y));
    r = o;
  }
  return r;
}
export function flipX(c) {
  const o = new Cv(c.w, c.h);
  for (let y = 0; y < c.h; y++) for (let x = 0; x < c.w; x++) o.set(c.w - 1 - x, y, c.get(x, y));
  return o;
}

// contact shadow: darken the receiving surface 1..off px toward bottom-right (light is top-left)
export function stamp(dst, spr, x, y, off = 1) {
  if (off > 0) {
    const done = new Set();
    for (let j = 0; j < spr.h; j++) for (let i = 0; i < spr.w; i++) {
      if (spr.get(i, j) === _) continue;
      for (let o = 1; o <= off; o++) {
        if (spr.get(i + o, j + o) !== _) continue;
        const k = (x + i + o) + ',' + (y + j + o);
        if (done.has(k)) continue;
        done.add(k);
        dst.darken(x + i + o, y + j + o);
      }
    }
  }
  dst.blit(spr, x, y);
}

// silhouette shading for organic shapes: bottom-right rim one step darker, top-left rim one step lighter
export function autoshade(c) {
  const o = c.clone();
  const t = (x, y) => c.get(x, y) === _;
  for (let y = 0; y < c.h; y++) for (let x = 0; x < c.w; x++) {
    const v = c.get(x, y);
    if (v === _) continue;
    if (t(x + 1, y + 1) && (t(x + 1, y) || t(x, y + 1))) o.set(x, y, DARK[v]);
    else if (t(x - 1, y - 1) && (t(x - 1, y) || t(x, y - 1))) o.set(x, y, LIGHT[v]);
  }
  return o;
}

// ---------------------------------------------------------------- PNG
const CRC = new Uint32Array(256).map((_, n) => {
  let c = n;
  for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
  return c >>> 0;
});
function crc32(buf) { let c = 0xffffffff; for (const b of buf) c = CRC[(c ^ b) & 0xff] ^ (c >>> 8); return (c ^ 0xffffffff) >>> 0; }
function chunk(type, data) {
  const len = Buffer.alloc(4); len.writeUInt32BE(data.length);
  const td = Buffer.concat([Buffer.from(type, 'ascii'), data]);
  const crc = Buffer.alloc(4); crc.writeUInt32BE(crc32(td));
  return Buffer.concat([len, td, crc]);
}
export function writePNG(file, w, h, rgba) {
  const raw = Buffer.alloc((w * 4 + 1) * h);
  for (let y = 0; y < h; y++) {
    raw[y * (w * 4 + 1)] = 0;
    Buffer.from(rgba.buffer, rgba.byteOffset + y * w * 4, w * 4).copy(raw, y * (w * 4 + 1) + 1);
  }
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(w, 0); ihdr.writeUInt32BE(h, 4); ihdr[8] = 8; ihdr[9] = 6;
  fs.writeFileSync(file, Buffer.concat([
    Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]),
    chunk('IHDR', ihdr), chunk('IDAT', zlib.deflateSync(raw, { level: 9 })), chunk('IEND', Buffer.alloc(0)),
  ]));
}
export function saveNative(file, cv) {
  const p = new Uint8Array(cv.w * cv.h * 4);
  for (let i = 0; i < cv.d.length; i++) {
    const v = cv.d[i];
    if (v === _) continue;
    p.set([...RGB[v], 255], i * 4);
  }
  writePNG(file, cv.w, cv.h, p);
}

// ---------------------------------------------------------------- 3x5 font for labels
const G = {
  A: '010101111101101', B: '110101110101110', C: '011100100100011', D: '110101101101110', E: '111100110100111',
  F: '111100110100100', G: '011100101101011', H: '101101111101101', I: '111010010010111', J: '001001001101010',
  K: '101101110101101', L: '100100100100111', M: '101111111101101', N: '110101101101101', O: '010101101101010',
  P: '110101110100100', Q: '010101101110011', R: '110101110101101', S: '011100010001110', T: '111010010010010',
  U: '101101101101111', V: '101101101101010', W: '101101111111101', X: '101101010101101', Y: '101101010010010',
  Z: '111001010100111', 0: '111101101101111', 1: '010110010010111', 2: '110001010100111', 3: '110001010001110',
  4: '101101111001001', 5: '111100110001110', 6: '011100111101111', 7: '111001010010010', 8: '111101111101111',
  9: '111101111001110', '-': '000000111000000', '.': '000000000000010', ':': '000010000010000',
  '/': '001001010100100', '(': '010100100100010', ')': '010001001001010', ' ': '000000000000000', ',': '000000000010100',
  '=': '000111000111000', '+': '000010111010000', "'": '010010000000000', '>': '100010001010100',
};

// ---------------------------------------------------------------- RGBA presentation sheet
export class Sheet {
  constructor(w, h, bg = [40, 40, 44]) {
    this.w = w; this.h = h; this.p = new Uint8Array(w * h * 4);
    this.rect(0, 0, w, h, bg);
  }
  px(x, y, c) { if (x < 0 || y < 0 || x >= this.w || y >= this.h) return; this.p.set([c[0], c[1], c[2], 255], (y * this.w + x) * 4); }
  rect(x, y, w, h, c) { for (let j = 0; j < h; j++) for (let i = 0; i < w; i++) this.px(x + i, y + j, c); }
  frame(x, y, w, h, c) { this.rect(x, y, w, 1, c); this.rect(x, y + h - 1, w, 1, c); this.rect(x, y, 1, h, c); this.rect(x + w - 1, y, 1, h, c); }
  // indexed art upscaled by an exact integer, nearest neighbour; transparent -> checker
  art(cv, x, y, s, checker = true) {
    for (let j = 0; j < cv.h; j++) for (let i = 0; i < cv.w; i++) {
      const v = cv.get(i, j);
      if (v === _) { if (checker) this.rect(x + i * s, y + j * s, s, s, (i + j) % 2 ? [58, 58, 64] : [70, 70, 76]); continue; }
      this.rect(x + i * s, y + j * s, s, s, RGB[v]);
    }
  }
  rgbArt(rgb, w, h, x, y, s) { // raw rgb buffer (for lighting preview)
    for (let j = 0; j < h; j++) for (let i = 0; i < w; i++) this.rect(x + i * s, y + j * s, s, s, rgb.slice((j * w + i) * 3, (j * w + i) * 3 + 3));
  }
  text(str, x, y, s = 2, c = [235, 232, 224]) {
    let cx = x;
    for (const ch of str.toUpperCase()) {
      const g = G[ch] ?? G[' '];
      for (let r = 0; r < 5; r++) for (let q = 0; q < 3; q++) if (g[r * 3 + q] === '1') this.rect(cx + q * s, y + r * s, s, s, c);
      cx += 4 * s;
    }
    return cx;
  }
  static textW(str, s = 2) { return str.length * 4 * s - s; }
  save(file) { writePNG(file, this.w, this.h, this.p); }
}
