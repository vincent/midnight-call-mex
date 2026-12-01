#!/usr/bin/env node
// Style v1 deliverables: palette strip + 128x96 sample scene, 256x192 mockup, parts sheet, night preview.
// usage: node tools/artgen/style_v1.mjs [outDir]
import fs from 'node:fs';
import path from 'node:path';
import { Cv, _, Sheet, RGB, HEX, RAMPS, DARK, hash2, mod, stamp, rot, flipX, saveNative } from './lib.mjs';
import {
  K, texAsphalt, texWalk, texCobble, texGrass, courtyard, roof, P, clothesline, S, person, awning, stool,
  palm, car, ambulance, CAR_SCHEMES,
} from './assets.mjs';

const OUT = path.resolve(process.argv[2] ?? 'art/style_v1');
fs.mkdirSync(OUT, { recursive: true });

const TEX = {
  asphalt: [0, 1, 2].map(texAsphalt), walk: [0, 1, 2].map(texWalk), cobble: [0, 1, 2].map(texCobble),
  grass: [0, 1, 2].map(texGrass), court: [0, 1, 2].map(courtyard),
};
const LOT = 0, ROAD = 1, WALK = 2;

// ---------------------------------------------------------------- scene helpers
class Scene {
  constructor(w, h) { this.cv = new Cv(w, h, K.A); this.cls = new Int8Array(w * h); }
  // 16x16 variants mixed 60/20/20 per cell, aligned to (ox, oy)
  fill(x0, y0, w, h, tex, cls, ox = x0, oy = y0, seed = 1) {
    const t = TEX[tex];
    for (let y = y0; y < y0 + h; y++) for (let x = x0; x < x0 + w; x++) {
      if (!this.cv.in(x, y)) continue;
      const lx = x - ox, ly = y - oy, r = hash2(Math.floor(lx / 16), Math.floor(ly / 16), seed);
      this.cv.set(x, y, t[r < 0.6 ? 0 : r < 0.8 ? 1 : 2].get(mod(lx, 16), mod(ly, 16)));
      this.cls[y * this.cv.w + x] = cls;
    }
  }
  c(x, y) { const { w, h } = this.cv; return this.cls[Math.min(h - 1, Math.max(0, y)) * w + Math.min(w - 1, Math.max(0, x))]; }
  // curb = 1 px lip (lit faces: pale, shaded faces: mid) + 1 px cast shadow on the road (right/bottom faces)
  curbs() {
    const { w, h } = this.cv, src = this.cv.clone();
    for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) {
      const k = this.c(x, y);
      if (k === WALK) {
        if (this.c(x - 1, y) === ROAD || this.c(x, y - 1) === ROAD) this.cv.set(x, y, K.CL);
        else if (this.c(x + 1, y) === ROAD || this.c(x, y + 1) === ROAD) this.cv.set(x, y, K.C);
      } else if (k === ROAD && (this.c(x - 1, y) === WALK || this.c(x, y - 1) === WALK)) {
        this.cv.set(x, y, DARK[src.get(x, y)]);
      }
    }
  }
  dashesV(x, y0, y1, phase = 0) { for (let y = y0; y <= y1; y++) if (mod(y + phase, 32) < 12) this.cv.set(x, y, K.CL); }
  dashesH(y, x0, x1, phase = 0) { for (let x = x0; x <= x1; x++) if (mod(x + phase, 32) < 12) this.cv.set(x, y, K.CL); }
}

function props(cv, bx, by, list) {
  for (const [kind, x, y, a, b] of list) {
    const X = bx + x, Y = by + y;
    if (kind === 'hut') roof(cv, X, Y, a, b, 'concL', 1, X * 31 + Y);
    else if (kind === 'line') stamp(cv, clothesline(a, X * 7 + Y), X, Y, 1);
    else if (kind === 'lineV') stamp(cv, rot(clothesline(a, X * 7 + Y), 1), X, Y, 1);
    else stamp(cv, P[kind], X, Y, 1);
  }
}

// ================================================================ 2. sample scene 128x96
function sampleScene() {
  const s = new Scene(128, 96);
  s.fill(0, 0, 80, 42, 'court', LOT);
  s.fill(80, 0, 48, 42, 'grass', WALK, 80, 0, 5);
  s.fill(0, 42, 128, 8, 'walk', WALK, 0, 42);
  s.fill(0, 50, 128, 26, 'asphalt', ROAD, 0, 50, 3);
  s.fill(0, 76, 128, 8, 'walk', WALK, 0, 76, 4);
  s.fill(0, 84, 128, 12, 'grass', WALK, 0, 84, 6);
  s.curbs();
  s.dashesH(62, 0, 127, 4);
  const cv = s.cv;
  roof(cv, 6, 3, 60, 36, 'terra', 2, 11);
  props(cv, 6, 3, [['tankStand', 6, 6], ['dish', 44, 8]]);
  stamp(cv, car(CAR_SCHEMES.red), 30, 66, 1);
  stamp(cv, palm(7), 94, 8, 2);
  return cv;
}

// ================================================================ 3. mockup 256x192
const MOCK = {
  left: [ // x, y, w, h, family, level, props
    [0, 0, 46, 34, 'terra', 2, [['tankStand', 4, 4], ['tank', 17, 5], ['dish', 36, 4], ['line', 6, 22, 20], ['ac', 38, 26]]],
    [46, 0, 38, 26, 'teal', 1, [['dish', 4, 4], ['dish', 10, 6], ['ac', 28, 4], ['gasTank', 5, 16], ['plant', 30, 18]]],
    [46, 26, 38, 30, 'conc', 2, [['hut', 3, 4, 11, 9], ['tankStand', 24, 4], ['ac', 6, 21], ['dish', 18, 22]]],
    [0, 34, 40, 40, 'terraL', 1, [['line', 4, 6, 22], ['tank', 29, 4], ['tank', 29, 14], ['plant', 4, 33], ['plant', 8, 34], ['dish', 20, 31]]],
    [40, 56, 44, 36, 'ochre', 3, [['hut', 29, 4, 11, 10], ['tankStand', 4, 4], ['tankStand', 16, 4], ['ac', 6, 26], ['dish', 22, 28]]],
    [0, 74, 40, 48, 'teal', 2, [['tank', 4, 4], ['dish', 30, 6], ['line', 4, 20, 30], ['line', 4, 28, 30], ['gasTank', 24, 39]]],
    [40, 92, 44, 34, 'terraD', 1, [['tankStand', 30, 4], ['ac', 4, 4], ['ac', 9, 4], ['dish', 20, 14], ['plant', 4, 26], ['plant', 8, 26], ['plant', 12, 26]]],
    [0, 122, 52, 36, 'conc', 1, [['tank', 4, 4], ['tank', 13, 4], ['dish', 40, 4], ['line', 6, 22, 24], ['hut', 36, 20, 12, 12]]],
    [52, 126, 32, 40, 'terraL', 2, [['tankStand', 4, 4], ['dish', 22, 6], ['ac', 20, 30], ['plant', 4, 32]]],
    [0, 158, 52, 34, 'tealL', 2, [['gasTank', 4, 4], ['tank', 40, 4], ['line', 6, 16, 30], ['dish', 42, 24]]],
    [52, 166, 32, 26, 'ochre', 1, [['tank', 4, 4], ['ac', 22, 4], ['plant', 14, 16]]],
  ],
  right: [
    [156, 0, 44, 40, 'terra', 2, [['tankStand', 4, 4], ['tankStand', 16, 4], ['line', 4, 22, 30], ['dish', 34, 30]]],
    [200, 0, 56, 30, 'concL', 1, [['gasTank', 4, 4], ['dish', 20, 4], ['dish', 26, 6], ['ac', 40, 4], ['ac', 45, 4], ['plant', 48, 22]]],
    [200, 30, 56, 44, 'teal', 2, [['hut', 40, 4, 12, 10], ['tank', 4, 6], ['ac', 30, 6], ['line', 4, 24, 30], ['dish', 42, 30]]],
    [156, 40, 44, 34, 'terraD', 1, [['tank', 32, 4], ['line', 4, 8, 22], ['dish', 6, 24], ['ac', 30, 26]]],
    [156, 74, 16, 38, 'ochre', 1, [['tank', 4, 4], ['plant', 6, 28]]],
    [172, 74, 24, 30, 'terraL', 2, [['dish', 4, 4], ['ac', 14, 4], ['tank', 8, 15]]],
    [196, 74, 60, 38, 'conc', 3, [['tankStand', 4, 4], ['tankStand', 16, 4], ['hut', 44, 6, 12, 10], ['line', 4, 24, 34], ['dish', 30, 6]]],
    [156, 144, 36, 48, 'tealL', 1, [['tank', 4, 4], ['line', 4, 16, 26], ['dish', 6, 34], ['gasTank', 20, 34]]],
    [192, 144, 30, 30, 'terra', 2, [['tankStand', 4, 4], ['dish', 18, 6], ['plant', 18, 20]]],
    [222, 144, 34, 48, 'terraD', 2, [['tank', 4, 4], ['tank', 14, 4], ['line', 4, 18, 24], ['dish', 6, 36], ['ac', 22, 36]]],
    [192, 174, 30, 18, 'conc', 1, [['ac', 4, 4], ['ac', 10, 4], ['dish', 20, 6]]],
  ],
};
const LAMPS = [[90, 24, 'L'], [90, 88, 'L'], [90, 160, 'L'], [142, 52, 'R'], [142, 176, 'R']];
const PALMS = [14, 50, 84, 182];

function mockup() {
  const s = new Scene(256, 192);
  s.fill(0, 0, 84, 192, 'court', LOT);
  s.fill(156, 0, 100, 192, 'court', LOT);
  s.fill(84, 0, 8, 192, 'walk', WALK, 84, 0, 2);
  s.fill(92, 0, 56, 192, 'asphalt', ROAD, 92, 0, 3);
  s.fill(114, 0, 12, 100, 'grass', WALK, 114, 0, 4);       // median (cut at the crossing)
  s.fill(114, 112, 12, 80, 'grass', WALK, 114, 112, 5);
  s.fill(148, 0, 8, 118, 'walk', WALK, 148, 0, 6);
  s.fill(148, 112, 108, 6, 'walk', WALK, 148, 112, 7);      // side street north sidewalk
  s.fill(172, 104, 24, 8, 'walk', WALK, 148, 112, 7);       // plaza in front of the stall
  s.fill(148, 118, 108, 20, 'cobble', ROAD, 148, 118, 8);   // cobblestone side street
  s.fill(148, 138, 108, 6, 'walk', WALK, 148, 138, 9);
  s.fill(148, 144, 8, 48, 'walk', WALK, 148, 138, 9);
  s.curbs();
  const cv = s.cv;
  // markings
  s.dashesV(100, 0, 97, 6); s.dashesV(100, 114, 191, 6);
  s.dashesV(139, 0, 97, 22); s.dashesV(139, 140, 191, 22);
  for (let y = 100; y < 112; y++) for (let x = 93; x < 147; x++) if ((x - 93) % 5 < 2) cv.set(x, y, hash2(x, y, 9) < 0.12 ? K.CL : K.W);
  // street details on the ground
  stamp(cv, S.drain, 92, 70, 0); stamp(cv, S.drain, 146, 66, 0); stamp(cv, S.drain, 92, 140, 0);
  stamp(cv, S.manhole, 104, 150, 0); stamp(cv, S.manhole, 210, 126, 0);
  // buildings, low to high so taller roofs shade lower ones
  const all = [...MOCK.left, ...MOCK.right].sort((a, b) => a[5] - b[5]);
  for (const [x, y, w, h, fam, lvl, pr] of all) { roof(cv, x, y, w, h, fam, lvl, x * 131 + y); props(cv, x, y, pr); }
  // stall corner
  stamp(cv, awning(), 178, 104, 2);
  for (let x = 179; x < 189; x++) cv.set(x, 114, K.CL);                 // counter
  [[179, K.R], [182, K.BL], [185, K.V3]].forEach(([x, c]) => stamp(cv, stool(c), x, 115, 1));
  stamp(cv, person(K.Y), 189, 114, 1);
  stamp(cv, person(K.BL), 86, 120, 1);
  stamp(cv, person(K.R), 151, 60, 1);
  stamp(cv, P.plant, 173, 105, 1); stamp(cv, P.plant, 192, 105, 1);
  for (const x of [150, 154, 166]) stamp(cv, S.bollard, x, 114, 1);
  // vehicles
  stamp(cv, rot(car(CAR_SCHEMES.taxi), 1), 93, 40, 1);
  stamp(cv, rot(car(CAR_SCHEMES.red), 3), 140, 160, 1);
  stamp(cv, rot(ambulance(), 3), 128, 150, 1);
  // lamps (unlit)
  for (const [x, y, side] of LAMPS) stamp(cv, side === 'L' ? S.lamp : flipX(S.lamp), x, y, 1);
  // palms over everything
  PALMS.forEach((cy, i) => stamp(cv, palm(20 + i * 3), 110, cy - 10, 2));
  return cv;
}

// ================================================================ presentation
const DIM = [150, 150, 158], BG = [40, 40, 44];

function paletteStrip(scene) {
  const W = 24 * 2 + 128 * 6, top = 64, rowH = 60;
  const H = top + RAMPS.length * rowH + 60 + 96 * 6 + 40;
  const sh = new Sheet(W, H, BG);
  sh.text('MIDNIGHT CALL MEX - STYLE V1 - PALETTE (32 COLOURS)', 24, 20, 3);
  RAMPS.forEach(([name, idx], r) => {
    const y = top + r * rowH;
    sh.text(name, 24, y + 10, 2);
    idx.forEach((ci, k) => {
      const x = 250 + k * 104;
      sh.rect(x - 1, y - 1, 90, 30, [20, 20, 22]);
      sh.rect(x, y, 88, 28, RGB[ci]);
      sh.text(`${String(ci).padStart(2, '0')}  ${HEX[ci]}`, x, y + 34, 2, DIM);
    });
  });
  const sy = top + RAMPS.length * rowH + 30;
  sh.text('SAMPLE SCENE - 128X96 NATIVE - SHOWN 6X NEAREST', 24, sy - 2, 2);
  sh.art(scene, 24, sy + 22, 6);
  sh.save(path.join(OUT, '02_palette_strip.png'));
}

function mockSheet(cv) {
  const W = 1024 + 48, H = 768 + 100;
  const sh = new Sheet(W, H, BG);
  sh.text('MOCKUP - 256X192 NATIVE (64 X 48 M AT 4 PX/M) - SHOWN 4X NEAREST - DE-LIT DAYLIGHT', 24, 20, 2);
  sh.art(cv, 24, 50, 4);
  // 16 px tile ruler along the edges (outside the art)
  for (let i = 0; i <= 256; i += 16) sh.rect(24 + i * 4, 44, 1, 5, DIM);
  for (let j = 0; j <= 192; j += 16) sh.rect(18, 50 + j * 4, 5, 1, DIM);
  sh.text('TICKS = 16 PX = 4 M. COLOURS USED: ' + cv.colors().size + ' OF 32', 24, 50 + 768 + 16, 2, DIM);
  sh.save(path.join(OUT, '03_mockup_4x.png'));
}

function partsSheet() {
  const items = [
    ['ASPHALT A', TEX.asphalt[0]], ['ASPHALT B', TEX.asphalt[1]], ['ASPHALT C', TEX.asphalt[2]],
    ['SIDEWALK A', TEX.walk[0]], ['SIDEWALK B', TEX.walk[1]], ['SIDEWALK C', TEX.walk[2]],
    ['COBBLE A', TEX.cobble[0]], ['COBBLE B', TEX.cobble[1]], ['COBBLE C', TEX.cobble[2]],
    ['GRASS A', TEX.grass[0]], ['GRASS B', TEX.grass[1]], ['GRASS C', TEX.grass[2]],
    ['COURTYARD A', TEX.court[0]],
    ['TANK', P.tank], ['TANK+BASE', P.tankStand], ['DISH', P.dish], ['AC UNIT', P.ac], ['LP TANK', P.gasTank],
    ['PLANT', P.plant], ['HATCH', P.hatch], ['CLOTHESLINE', clothesline(22, 5)],
    ['LAMP UNLIT', S.lamp], ['BOLLARD', S.bollard], ['DRAIN', S.drain], ['MANHOLE', S.manhole],
    ['PERSON', person(K.BL)], ['STOOL', stool(K.R)], ['STALL AWNING', awning()],
    ['PALM', palm(20)], ['PALM 2', palm(23)],
    ['CAR TAXI', car(CAR_SCHEMES.taxi)], ['CAR RED', car(CAR_SCHEMES.red)], ['CAR TEAL', car(CAR_SCHEMES.teal)],
    ['CAR WHITE', car(CAR_SCHEMES.white)], ['AMBULANCE', ambulance()],
  ];
  const sc = 6, pad = 16, W = 1260;
  let x = 24, y = 60, rowH = 0; const pos = [];
  for (const [name, c] of items) {
    const label = `${name} ${c.w}X${c.h}`;
    const cw = Math.max(c.w * sc, Sheet.textW(label, 2)) + pad;
    const ch = c.h * sc + 24 + pad;
    if (x + cw > W - 24) { x = 24; y += rowH; rowH = 0; }
    pos.push([label, c, x, y]); x += cw; rowH = Math.max(rowH, ch);
  }
  const H = y + rowH + 40;
  const sh = new Sheet(W, H, BG);
  sh.text('MOCKUP PARTS - NATIVE SIZE LABELLED - SHOWN 6X - PREVIEW, NOT FINAL SHEETS', 24, 20, 2);
  for (const [label, c, px, py] of pos) {
    sh.text(label, px, py, 2, DIM);
    sh.frame(px - 1, py + 15, c.w * sc + 2, c.h * sc + 2, [90, 90, 98]);
    sh.art(c, px, py + 16, sc);
  }
  sh.save(path.join(OUT, '03b_mockup_parts_6x.png'));
  // native atlas, 2 px transparent padding
  let ax = 2, ay = 2, aw = 0, rh = 0; const at = [];
  for (const [, c] of items) { if (ax + c.w + 2 > 160) { ax = 2; ay += rh + 2; rh = 0; } at.push([c, ax, ay]); ax += c.w + 2; rh = Math.max(rh, c.h); aw = Math.max(aw, ax); }
  const atlas = new Cv(aw, ay + rh + 2);
  for (const [c, px, py] of at) atlas.blit(c, px, py);
  saveNative(path.join(OUT, '03c_parts_native_1x.png'), atlas);
}

// runtime-lighting simulation (NOT an asset): multiply by night tint + stepped point lights
function nightPreview(cv) {
  const lights = [
    ...LAMPS.map(([x, y, s]) => ({ x: s === 'L' ? x + 6.5 : x + 0.5, y: y + 0.5, r: 30, c: [1.0, 0.72, 0.42], k: 1.1 })),
    { x: 184, y: 112, r: 34, c: [1.0, 0.62, 0.3], k: 1.4 },
    { x: 132, y: 146, r: 20, c: [0.95, 0.95, 0.85], k: 0.9 },
  ];
  const tint = [0.22, 0.27, 0.45], out = new Uint8Array(cv.w * cv.h * 3);
  for (let y = 0; y < cv.h; y++) for (let x = 0; x < cv.w; x++) {
    const v = cv.get(x, y), base = RGB[v === _ ? 0 : v], L = [...tint];
    for (const l of lights) {
      const d = Math.hypot(x + 0.5 - l.x, y + 0.5 - l.y) / l.r;
      if (d >= 1) continue;
      const f = Math.ceil((1 - d) * 4) / 4 * l.k; // 4 hard steps, no smooth falloff
      for (let i = 0; i < 3; i++) L[i] += l.c[i] * f * 0.8;
    }
    for (let i = 0; i < 3; i++) out[(y * cv.w + x) * 3 + i] = Math.min(255, Math.round(base[i] * Math.min(L[i], 1.25)));
  }
  const sh = new Sheet(1024 + 48, 768 + 100, BG);
  sh.text('RUNTIME LIGHTING SIMULATION - NOT AN ASSET - NIGHT TINT X STEPPED POINT LIGHTS', 24, 20, 2);
  sh.rgbArt(out, cv.w, cv.h, 24, 50, 4);
  sh.text('SAME DE-LIT ART AS 03. COLOURS HERE ARE OFF-PALETTE BY DESIGN (LIGHT IS APPLIED IN ENGINE).', 24, 50 + 768 + 16, 2, DIM);
  sh.save(path.join(OUT, '04_night_preview_4x.png'));
}

// ---------------------------------------------------------------- run
const scene = sampleScene(), mock = mockup();
saveNative(path.join(OUT, '02_sample_scene_1x.png'), scene);
saveNative(path.join(OUT, '03_mockup_1x.png'), mock);
paletteStrip(scene);
mockSheet(mock);
partsSheet();
nightPreview(mock);
for (const [n, c] of [['scene', scene], ['mockup', mock]]) {
  const bad = [...c.colors()].filter(i => i < 0 || i > 31);
  console.log(`${n}: ${c.w}x${c.h}, ${c.colors().size} palette colours used, out-of-palette: ${bad.length}`);
}
console.log('wrote', fs.readdirSync(OUT).join(', '));
