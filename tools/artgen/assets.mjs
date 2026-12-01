// Style v1 assets: textures, props, vehicles, vegetation. All native size, palette indices only.
import { Cv, _, sprite, rng, mod, DARK, LIGHT, stamp } from './lib.mjs';

// palette index names
export const K = {
  INK: 0, AD: 1, A: 2, AL: 3, CD: 4, C: 5, CM: 6, CL: 7, W: 8,
  T0: 9, T1: 10, T2: 11, T3: 12, T4: 13, S0: 14, S1: 15, S2: 16, S3: 17,
  V0: 18, V1: 19, V2: 20, V3: 21, V4: 22, RD: 23, R: 24, O: 25, Y: 26,
  E0: 27, E1: 28, E2: 29, PK: 30, BL: 31,
};

const wrapSet = (c, x, y, v) => c.set(mod(x, c.w), mod(y, c.h), v);

// ================================================================ GROUND 16x16, seamless
export function texAsphalt(v) {
  const c = new Cv(16, 16, K.A), R = rng(101 + v * 7);
  for (let y = 0; y < 16; y++) for (let x = 0; x < 16; x++) {
    const r = R();
    if (r < 0.035) c.set(x, y, K.AL); else if (r < 0.065) c.set(x, y, K.AD);
  }
  if (v === 1) { // oil stain
    for (const [x, y] of [[5, 9], [6, 9], [7, 9], [4, 10], [5, 10], [6, 10], [7, 10], [8, 10], [5, 11], [6, 11], [7, 11], [6, 12]]) c.set(x, y, K.AD);
  }
  if (v === 2) { // hairline crack, wraps across the tile edge
    let x = 11, y = 12;
    for (let i = 0; i < 11; i++) { wrapSet(c, x, y, K.AD); y++; if (i % 3 !== 1) x++; }
  }
  return c;
}

export function texWalk(v) {
  const c = new Cv(16, 16, K.CM), R = rng(201 + v * 7);
  for (let y = 0; y < 16; y++) for (let x = 0; x < 16; x++) {
    const r = R();
    if (r < 0.015) c.set(x, y, K.CL); else if (r < 0.045) c.set(x, y, K.C);
  }
  if (v === 2) { // patched slab, bottom-left
    for (let y = 8; y < 16; y++) for (let x = 0; x < 8; x++) c.set(x, y, R() < 0.1 ? K.CD : K.C);
  }
  for (let i = 0; i < 16; i++) { c.set(i, 0, K.C); c.set(i, 8, K.C); c.set(0, i, K.C); c.set(8, i, K.C); }
  if (v === 2) for (let i = 0; i < 9; i++) { c.set(i, 8, K.CD); c.set(0, 8 + Math.min(i, 7), K.CD); c.set(8, 8 + Math.min(i, 7), K.CD); }
  if (v === 1) for (let i = 0; i < 5; i++) c.set(10 + i, 2 + i - (i > 2 ? 1 : 0), K.C); // cracked slab
  return c;
}

const COBBLE_ROWS = [[4, 5, 3, 4], [5, 4, 4, 3], [3, 4, 5, 4], [4, 3, 4, 5]];
const COBBLE_OFF = [0, 2, 1, 3];
export function texCobble(v) {
  const c = new Cv(16, 16, K.AL), R = rng(301 + v * 13);
  COBBLE_ROWS.forEach((ws, ri) => {
    let x = COBBLE_OFF[ri];
    ws.forEach((w, si) => {
      let body = K.E1, hi = K.E2, sh = K.E0;
      const r = R();
      if (v === 1 && r < 0.3) { body = K.E0; hi = K.E1; sh = K.E0; } if (v === 1 && r > 0.85) { hi = K.E1; } // worn stones
      if (v === 2 && ri === 2 && si === 1) { body = K.E0; hi = K.E0; sh = K.E0; } // sunken stone
      if (v === 2 && ri === 0 && si === 2) { body = K.E2; hi = K.T4; sh = K.E1; } // new pale stone
      const sw = w - 1;
      for (let j = 0; j < 3; j++) for (let i = 0; i < sw; i++) {
        if (sw >= 4 && i === sw - 1 && j === 2) continue; // knock off one corner
        let col = body;
        if (j === 0 && i < sw - 1) col = hi;
        if (j === 2 && i > 0) col = sh;
        wrapSet(c, x + i, ri * 4 + j, col);
      }
      x += w;
    });
  });
  return c;
}

export function texGrass(v) {
  const c = new Cv(16, 16, K.V1), R = rng(401 + v * 7);
  for (let y = 0; y < 16; y++) for (let x = 0; x < 16; x++) {
    const r = R();
    if (r < 0.14) c.set(x, y, K.V2); else if (r < 0.19) c.set(x, y, K.V0); else if (r < 0.205) c.set(x, y, K.V3);
  }
  if (v === 1) for (const [x, y] of [[3, 4], [12, 11], [7, 13]]) c.set(x, y, K.V3); // small flowers
  if (v === 2) for (const [x, y] of [[9, 3], [10, 3], [10, 4], [11, 4], [9, 4]]) c.set(x, y, K.E1); // bare patch
  return c;
}

export const courtyard = v => texWalk(v).map(i => DARK[i]); // lot ground between buildings

// ================================================================ ROOFS
export const FAM = {
  terra: { sh: K.T1, f: K.T2, hi: K.T3, par: K.T4 },
  terraL: { sh: K.T2, f: K.T3, hi: K.T4, par: K.W },
  terraD: { sh: K.T0, f: K.T1, hi: K.T2, par: K.T3 },
  teal: { sh: K.S0, f: K.S1, hi: K.S2, par: K.S3 },
  tealL: { sh: K.S1, f: K.S2, hi: K.S3, par: K.CL },
  conc: { sh: K.CD, f: K.C, hi: K.CM, par: K.CL },
  concL: { sh: K.C, f: K.CM, hi: K.CL, par: K.W },
  ochre: { sh: K.E0, f: K.E1, hi: K.E2, par: K.T4 },
};

// flat roof with 1 px parapet; drop shadow 1-2 px by height level
export function roof(cv, x, y, w, h, fam, lvl, seed) {
  const F = FAM[fam], R = rng(seed);
  const off = Math.min(2, lvl), done = new Set();
  for (let o = 1; o <= off; o++) {
    for (let j = 0; j < h; j++) { const k = `${x + w - 1 + o},${y + j + o}`; if (!done.has(k)) { done.add(k); cv.darken(x + w - 1 + o, y + j + o); } }
    for (let i = 0; i < w - 1; i++) { const k = `${x + i + o},${y + h - 1 + o}`; if (!done.has(k)) { done.add(k); cv.darken(x + i + o, y + h - 1 + o); } }
  }
  for (let j = 0; j < h; j++) for (let i = 0; i < w; i++) {
    const r = R();
    cv.set(x + i, y + j, r < 0.015 ? F.sh : F.f);
  }
  for (let i = 0; i < w; i++) { cv.set(x + i, y, F.par); cv.set(x + i, y + h - 1, F.hi); }
  for (let j = 0; j < h; j++) { cv.set(x, y + j, F.par); cv.set(x + w - 1, y + j, F.hi); }
  for (let i = 1; i < w - 1; i++) cv.set(x + i, y + 1, F.sh);
  for (let j = 1; j < h - 1; j++) cv.set(x + 1, y + j, F.sh);
}

// ================================================================ ROOFTOP PROPS
export const P = {
  tank: sprite([ // tinaco, 2 m, 8x8
    '..0000..',
    '.044330.',
    '04554320',
    '04566320',
    '03466210',
    '03222110',
    '.022110.',
    '..0000..',
  ]),
  dish: sprite(['.77.', '7876', '7705', '.65.']), // 1 m, 4x4
  ac: sprite(['7776', '7445', '6554']), // 1 x 0.7 m, 4x3
  gasTank: sprite([ // stationary LP tank, 2.5 x 1.25 m, 10x5
    '.00000000.',
    '0788888770',
    '0777477760',
    '0666666650',
    '.00000000.',
  ]),
  plant: sprite(['clc', 'lkj', 'bja']), // potted plant, 3x3
  hatch: sprite(['7776', '7556', '7556', '6554']), // roof hatch, 4x4
};
// tank on a 2.5 m concrete base, 10x10
P.tankStand = (() => {
  const c = new Cv(10, 10, K.C);
  for (let i = 0; i < 10; i++) { c.set(i, 0, K.CM); c.set(0, i, K.CM); c.set(i, 9, K.CD); c.set(9, i, K.CD); }
  stamp(c, P.tank, 1, 1, 1);
  return c;
})();

export function clothesline(len, seed) {
  const c = new Cv(len, 3), R = rng(seed);
  const cols = [K.R, K.BL, K.Y, K.W, K.PK, K.S3, K.O, K.E2];
  for (let x = 1; x < len - 1; x++) c.set(x, 0, K.CM);
  c.set(0, 0, K.INK); c.set(len - 1, 0, K.INK);
  let x = 2;
  while (x < len - 3) {
    const gw = R() < 0.6 ? 2 : 3, col = cols[Math.floor(R() * cols.length)], long = R() < 0.4;
    c.rect(x, 0, gw, 2, col);
    for (let i = 0; i < gw; i++) c.set(x + i, 1, DARK[col]);
    if (long) c.set(x, 2, DARK[col]);
    x += gw + 1 + (R() < 0.3 ? 1 : 0);
  }
  return c;
}

// ================================================================ STREET
export const S = {
  lamp: sprite(['44444477', '0.....66']), // pole base + 5 px arm + head, arm points right; unlit
  bollard: sprite(['6']),
  drain: sprite(['04', '40', '04', '40']),
  manhole: sprite(['.11.', '1431', '1341', '.11.']),
};
export function person(shirt) { return sprite([[shirt, 0, shirt].map(v => v.toString(32)).join(''), [DARK[shirt], DARK[shirt], DARK[shirt]].map(v => v.toString(32)).join('')]); }

// food stall awning 12x10 (3 x 2.5 m), striped, valance on the customer side (bottom)
export function awning(a = K.O, b = K.Y) {
  const c = new Cv(12, 10);
  for (let y = 0; y < 10; y++) for (let x = 0; x < 12; x++) {
    let v = Math.floor(x / 2) % 2 === 0 ? a : b;
    if (y === 0 || x === 0) v = LIGHT[v];
    if (x === 11 || y === 8) v = DARK[v];
    if (y === 9) v = x % 2 ? K.R : K.RD;
    c.set(x, y, v);
  }
  return c;
}
export const stool = col => sprite([[col, col].map(v => v.toString(32)).join(''), [col, DARK[col]].map(v => v.toString(32)).join('')]);

// ================================================================ VEGETATION
export function palm(seed) {
  // 8 discrete fronds (N, NE, E, SE, S, SW, W, NW) with light midrib, serrated leaflets, tips curling clockwise.
  // Tone per frond follows the top-left light: NW side lit, SE side shaded.
  const c = new Cv(20, 20), R = rng(seed);
  const F = [ // dir, curl, origin, length, tone
    [[0, -1], [1, 0], [10, 8], 8, K.V3], [[1, -1], [1, 0], [11, 8], 6, K.V2],
    [[1, 0], [0, 1], [11, 10], 8, K.V1], [[1, 1], [0, 1], [11, 11], 6, K.V1],
    [[0, 1], [-1, 0], [9, 11], 8, K.V1], [[-1, 1], [-1, 0], [8, 11], 6, K.V2],
    [[-1, 0], [0, -1], [8, 9], 8, K.V3], [[-1, -1], [0, -1], [8, 8], 6, K.V3],
  ];
  for (let y = 0; y < 20; y++) for (let x = 0; x < 20; x++) { // dense crown core under the fronds
    const ddx = x + 0.5 - 10, ddy = y + 0.5 - 10;
    if (ddx * ddx + ddy * ddy < 11) c.set(x, y, ddx + ddy < 0 ? K.V2 : K.V1);
  }
  const core = c.clone();
  for (const [[dx, dy], [cx, cy], [ox, oy], len0, tone] of F) {
    const len = len0 - (R() < 0.35 ? 1 : 0), diag = dx !== 0 && dy !== 0;
    const pts = [];
    for (let i = 0; i < len; i++) pts.push([ox + dx * i, oy + dy * i]);
    const [lx, ly] = pts[pts.length - 1];
    pts[pts.length - 1] = [lx + cx, ly + cy]; pts.push([lx + dx + cx, ly + dy + cy]);
    const leaf = (x, y, v) => { if (c.get(x, y) === _ || core.get(x, y) !== _) c.set(x, y, v); };
    pts.forEach(([x, y], i) => {
      if (i === 0 || i >= pts.length - 2) return;
      if (diag) { leaf(x, y + dy, tone); leaf(x + dx, y, tone); if (i % 2 === 1) { leaf(x + dy, y - dx, DARK[tone]); leaf(x - dy, y + dx, DARK[tone]); } }
      else { leaf(x + dy, y + dx, tone); leaf(x - dy, y - dx, tone); if (i % 2 === 1 && i > 1) { leaf(x + 2 * dy - dx, y + 2 * dx - dy, DARK[tone]); leaf(x - 2 * dy - dx, y - 2 * dx - dy, DARK[tone]); } }
    });
    pts.forEach(([x, y], i) => c.set(x, y, i === pts.length - 1 ? tone : LIGHT[tone]));
  }
  c.set(9, 9, K.E1); c.set(10, 9, K.E0); c.set(9, 10, K.E0); c.set(10, 10, K.T0); // crown
  return c;
}

// ================================================================ VEHICLES (drawn facing right; symmetric shading)
export const CAR_SCHEMES = {
  taxi: { b: K.PK, sh: K.RD, hi: K.PK, roof: K.W, lamp: K.W },
  red: { b: K.R, sh: K.RD, hi: K.O, roof: K.R, lamp: K.W },
  teal: { b: K.S2, sh: K.S1, hi: K.S3, roof: K.S3, lamp: K.W },
  white: { b: K.CL, sh: K.CM, hi: K.W, roof: K.W, lamp: K.Y },
  blue: { b: K.BL, sh: K.S0, hi: K.S3, roof: K.BL, lamp: K.W },
};
export function car(s) { // 18x8 = 4.5 x 1.9 m
  const c = new Cv(18, 8);
  for (let y = 0; y < 8; y++) for (let x = 0; x < 18; x++) {
    const ex = x === 0 || x === 17, ey = y === 0 || y === 7;
    if (ex && ey) continue;
    if (ex || ey) { c.set(x, y, K.INK); continue; }
    let v = y === 1 || y === 6 ? s.sh : s.b;
    if (x >= 5 && x <= 9 && y >= 2 && y <= 5) v = s.roof;
    if ((x === 10 || x === 11 || x === 3 || x === 4) && y >= 2 && y <= 5) v = K.S0;
    if ((x === 13 || x === 14) && (y === 3 || y === 4)) v = s.hi;
    c.set(x, y, v);
  }
  c.set(11, 2, K.S2);
  c.set(16, 1, s.lamp); c.set(16, 6, s.lamp); c.set(1, 1, K.R); c.set(1, 6, K.R);
  return c;
}
export function ambulance() { // 22x8 = 5.5 x 2.1 m
  const c = new Cv(22, 8);
  for (let y = 0; y < 8; y++) for (let x = 0; x < 22; x++) {
    const ex = x === 0 || x === 21, ey = y === 0 || y === 7;
    if (ex && ey) continue;
    if (ex || ey) { c.set(x, y, K.INK); continue; }
    let v = K.W;
    if (y === 1 || y === 6) v = x >= 2 && x <= 14 ? K.R : K.CL;
    if (x === 16) v = K.CM;                                  // box/cab seam
    if (x === 1 && y >= 2 && y <= 5) v = K.CL;               // rear doors
    if ((x === 18 || x === 19) && y >= 2 && y <= 5) v = K.S0; // windshield
    c.set(x, y, v);
  }
  for (let y = 2; y <= 5; y++) for (let x = 7; x <= 8; x++) c.set(x, y, K.R); // roof cross
  for (let x = 6; x <= 9; x++) { c.set(x, 3, K.R); c.set(x, 4, K.R); }
  c.set(15, 2, K.R); c.set(15, 3, K.R); c.set(15, 4, K.BL); c.set(15, 5, K.BL); // light bar (unlit)
  c.set(19, 2, K.S2);
  c.set(20, 1, K.Y); c.set(20, 6, K.Y); c.set(1, 1, K.R); c.set(1, 6, K.R);
  return c;
}
