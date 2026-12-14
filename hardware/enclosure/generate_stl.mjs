/**
 * SISTCAP Bus Safety Enclosure — Zero-Dependency Watertight Binary STL Builder & Print Packager
 *
 * Generates exact print-ready watertight binary .stl files matching sistcap_case_params.scad:
 *   - out/sistcap_case_base.stl
 *   - out/sistcap_case_lid.stl
 *   - out/PRINT_SETTINGS.txt
 *   - out/sistcap_3d_print_pack.zip
 *
 * Run: node hardware/enclosure/generate_stl.mjs
 */

import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';
import { fileURLToPath } from 'node:url';
import { generatePreviewHtml } from './build_preview.mjs';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const OUT_DIR = path.join(__dirname, 'out');

// Exact shared enclosure specs (mm) — Slim Low-Cost Closed-Lid Edition
export const PARAMS = {
  WALL_T: 1.4,
  FLOOR_T: 1.2,
  LID_T: 1.2,
  CORNER_R: 6.0,
  FIT_CLEAR: 0.22,
  OVERLAP: 0.25,

  BB_LEN: 175.0,
  BB_WID: 67.0,
  BB_THK: 8.0,
  BB_MARGIN: 1.4,
  get BB_BAY_L() { return this.BB_LEN + this.BB_MARGIN; }, // 176.4
  get BB_BAY_W() { return this.BB_WID + this.BB_MARGIN; }, // 68.4

  FRONT_BAY_W: 21.6,
  LEFT_BAY_L: 26.6,

  get INNER_L() { return this.LEFT_BAY_L + this.BB_BAY_L + 1.2; }, // 204.2
  get INNER_W() { return this.FRONT_BAY_W + this.BB_BAY_W + 1.2; }, // 91.2
  INNER_H: 44.0,

  get BOX_L() { return this.INNER_L + 2 * this.WALL_T; }, // 207.0
  get BOX_W() { return this.INNER_W + 2 * this.WALL_T; }, // 94.0
  get BASE_H() { return this.FLOOR_T + this.INNER_H; },   // 45.4

  get BB_X0() { return this.BOX_L - this.WALL_T - 0.4 - this.BB_BAY_L; }, // 28.8
  get BB_Y0() { return this.BOX_W - this.WALL_T - 0.6 - this.BB_BAY_W; }, // 23.6
  get BB_Y_CENTER() { return this.BB_Y0 + this.BB_BAY_W / 2; },           // 57.8

  // 1. Left-wall HC-SR04 eyes (centered on Left End Wall)
  US_EYE_D: 16.6,
  US_EYE_PITCH: 26.0,
  get US_CENTER_Y() { return this.BOX_W / 2; }, // 47.0
  US_CENTER_Z: 27.0,

  // 2. Right-wall Rectangular USB-C port hole (opposite left wall)
  USB_RECT_W: 18.0,
  USB_RECT_H: 13.0,
  get USB_CENTER_Y() { return this.BB_Y_CENTER; }, // 57.8
  USB_CENTER_Z: 19.5,

  // 3. Front-wall ESP32-CAM lens hole (centered in middle of Front Wall)
  CAM_HOLE_D: 12.4,
  get CAM_CENTER_X() { return this.BOX_L / 2; }, // 103.5
  CAM_CENTER_Z: 26.5,

  // 4. Top lid Buzzer micro-holes (Left-Rear corner bay behind HC-SR04)
  BUZ_CENTER_X: 17.5,
  BUZ_CENTER_Y: 72.0,
  BUZ_HOLE_D: 2.2,
  BUZ_PITCH: 4.4,
};

const M_SUB = 8; // subdivisions per side of grid cell => 32 vertices per circular hole

class SolidShell {
  constructor(name) {
    this.name = name;
    this.verts = [];
    this.vertMap = new Map();
    this.tris = [];
  }

  addVertex(x, y, z) {
    const qx = Math.round(x * 1e4) / 1e4;
    const qy = Math.round(y * 1e4) / 1e4;
    const qz = Math.round(z * 1e4) / 1e4;
    const key = `${qx}|${qy}|${qz}`;
    const existing = this.vertMap.get(key);
    if (existing !== undefined) return existing;
    const idx = this.verts.length;
    this.verts.push([qx, qy, qz]);
    this.vertMap.set(key, idx);
    return idx;
  }

  addTri(a, b, c) {
    if (a === b || b === c || a === c) return;
    const va = this.verts[a];
    const vb = this.verts[b];
    const vc = this.verts[c];
    const ux = vb[0] - va[0], uy = vb[1] - va[1], uz = vb[2] - va[2];
    const vx = vc[0] - va[0], vy = vc[1] - va[1], vz = vc[2] - va[2];
    const nx = uy * vz - uz * vy;
    const ny = uz * vx - ux * vz;
    const nz = ux * vy - uy * vx;
    if (nx * nx + ny * ny + nz * nz < 1e-14) return;
    this.tris.push([a, b, c]);
  }

  addQuad(a, b, c, d) {
    this.addTri(a, b, c);
    this.addTri(a, c, d);
  }

  validateManifold() {
    const directed = new Map();
    const undirected = new Map();
    let volume6 = 0;

    for (const [a, b, c] of this.tris) {
      const pairs = [[a, b], [b, c], [c, a]];
      for (const [u, v] of pairs) {
        const dk = `${u}->${v}`;
        directed.set(dk, (directed.get(dk) || 0) + 1);
        const lo = Math.min(u, v), hi = Math.max(u, v);
        const uk = `${lo}:${hi}`;
        undirected.set(uk, (undirected.get(uk) || 0) + 1);
      }
      const va = this.verts[a], vb = this.verts[b], vc = this.verts[c];
      volume6 +=
        va[0] * (vb[1] * vc[2] - vb[2] * vc[1]) -
        va[1] * (vb[0] * vc[2] - vb[2] * vc[0]) +
        va[2] * (vb[0] * vc[1] - vb[1] * vc[0]);
    }

    let openEdges = 0;
    let nonManifoldEdges = 0;
    for (const count of undirected.values()) {
      if (count === 1) openEdges++;
      else if (count !== 2) nonManifoldEdges++;
    }
    let mismatchedWinding = 0;
    for (const dk of directed.keys()) {
      const [u, v] = dk.split('->');
      if (directed.get(dk) !== 1 || directed.get(`${v}->${u}`) !== 1) {
        mismatchedWinding++;
      }
    }

    const volumeMm3 = volume6 / 6;
    if (openEdges || nonManifoldEdges || mismatchedWinding || volumeMm3 <= 0) {
      throw new Error(
        `Manifold check failed for "${this.name}": tris=${this.tris.length}, open=${openEdges}, nonManifold=${nonManifoldEdges}, badWinding=${mismatchedWinding}, volume=${volumeMm3.toFixed(2)}`
      );
    }
    return { tris: this.tris.length, volumeMm3 };
  }
}

function uniqueSorted(values) {
  const sorted = [...values].sort((a, b) => a - b);
  const out = [];
  for (const val of sorted) {
    if (out.length === 0 || Math.abs(val - out[out.length - 1]) > 1e-4) {
      out.push(Math.round(val * 1e4) / 1e4);
    }
  }
  return out;
}

/**
 * Builds a single strictly watertight manifold plate in local coordinates
 * (u in [u0..u1], v in [v0..v1], w in [w0..w1]) using a right-handed basis to3D(u,v,w).
 * Supports disjoint rectangular holes and disjoint circular holes via conformal radial cells.
 */
function buildConformalPlateShell(name, {
  u0, u1, v0, v1, w0, w1,
  roundR = 0,
  rectHoles = [],
  circleHoles = [],
  to3D = (u, v, w) => [u, v, w],
}) {
  const shell = new SolidShell(name);
  const uCuts = [u0, u1];
  const vCuts = [v0, v1];
  if (roundR > 0) {
    uCuts.push(u0 + roundR, u1 - roundR);
    vCuts.push(v0 + roundR, v1 - roundR);
  }

  for (const r of rectHoles) {
    uCuts.push(r.u0, r.u1);
    vCuts.push(r.v0, r.v1);
  }
  const circleBoxes = circleHoles.map((c) => {
    const halfU = c.padU || c.pad || Math.max(c.r + 1.1, c.r * 1.22);
    const halfV = c.padV || c.pad || Math.max(c.r + 1.1, c.r * 1.22);
    const bu0 = c.cu - halfU, bu1 = c.cu + halfU;
    const bv0 = c.cv - halfV, bv1 = c.cv + halfV;
    if (bu0 <= u0 || bu1 >= u1 || bv0 <= v0 || bv1 >= v1) {
      throw new Error(`Circle hole outside plate bounds in ${name}`);
    }
    uCuts.push(bu0, bu1);
    vCuts.push(bv0, bv1);
    return { ...c, u0: bu0, u1: bu1, v0: bv0, v1: bv1 };
  });

  const U = uniqueSorted(uCuts);
  const V = uniqueSorted(vCuts);
  for (const c of circleBoxes) {
    if (U.some((u) => u > c.u0 + 1e-4 && u < c.u1 - 1e-4) || V.some((v) => v > c.v0 + 1e-4 && v < c.v1 - 1e-4)) {
      throw new Error(`Circle cell [${c.cu}, ${c.cv}] split by another cut in ${name}; align padU/padV across shared rows/cols`);
    }
  }
  const nu = U.length - 1;
  const nv = V.length - 1;
  if (roundR > 0) {
    if (Math.abs(U[1] - (u0 + roundR)) > 1e-3 || Math.abs(U[nu - 1] - (u1 - roundR)) > 1e-3 ||
        Math.abs(V[1] - (v0 + roundR)) > 1e-3 || Math.abs(V[nv - 1] - (v1 - roundR)) > 1e-3) {
      throw new Error(`Hole cut intrudes into ${roundR}mm rounded corner band in ${name}`);
    }
  }

  const isRectHoleCell = (iu, iv) => {
    const cu = (U[iu] + U[iu + 1]) / 2;
    const cv = (V[iv] + V[iv + 1]) / 2;
    return rectHoles.some((r) => cu > r.u0 && cu < r.u1 && cv > r.v0 && cv < r.v1);
  };

  const findCircleInCell = (iu, iv) => {
    const cu = (U[iu] + U[iu + 1]) / 2;
    const cv = (V[iv] + V[iv + 1]) / 2;
    return circleBoxes.find((c) => cu > c.u0 && cu < c.u1 && cv > c.v0 && cv < c.v1) || null;
  };

  const solid = Array.from({ length: nu }, (_, iu) =>
    Array.from({ length: nv }, (_, iv) => !isRectHoleCell(iu, iv))
  );

  const addPt = (u, v, w) => {
    const [x, y, z] = to3D(u, v, w);
    return shell.addVertex(x, y, z);
  };

  // Canonical edge vertex IDs: always interpolate from smaller endpoint -> larger endpoint
  // so adjacent cells share bit-for-bit identical vertex IDs regardless of traversal direction.
  const hEdge = (iu, iv, w) => {
    const uA = U[iu], uB = U[iu + 1], vFix = V[iv];
    const pts = [];
    for (let k = 0; k <= M_SUB; k++) pts.push(addPt(uA + (k / M_SUB) * (uB - uA), vFix, w));
    return pts;
  };
  const vEdge = (iu, iv, w) => {
    const uFix = U[iu], vA = V[iv], vB = V[iv + 1];
    const pts = [];
    for (let k = 0; k <= M_SUB; k++) pts.push(addPt(uFix, vA + (k / M_SUB) * (vB - vA), w));
    return pts;
  };

  const cellOuterRing = (iu, iv, w) => {
    const bot = hEdge(iu, iv, w).slice(0, M_SUB);
    const right = vEdge(iu + 1, iv, w).slice(0, M_SUB);
    const top = hEdge(iu, iv + 1, w).reverse().slice(0, M_SUB);
    const left = vEdge(iu, iv, w).reverse().slice(0, M_SUB);
    return [...bot, ...right, ...top, ...left];
  };

  const stitchPerimeterChain = (ptsBot, ptsTop) => {
    for (let k = 0; k < ptsBot.length - 1; k++) {
      shell.addQuad(ptsBot[k], ptsBot[k + 1], ptsTop[k + 1], ptsTop[k]);
    }
  };

  const cornerSpec = (iu, iv) => {
    if (roundR <= 0) return null;
    if (iu === 0 && iv === 0) return { cx: u0 + roundR, cy: v0 + roundR, a0: Math.PI, mx: u0 + 0.55 * roundR, my: v0 + 0.55 * roundR, kind: 'BL' };
    if (iu === nu - 1 && iv === 0) return { cx: u1 - roundR, cy: v0 + roundR, a0: 1.5 * Math.PI, mx: u1 - 0.55 * roundR, my: v0 + 0.55 * roundR, kind: 'BR' };
    if (iu === nu - 1 && iv === nv - 1) return { cx: u1 - roundR, cy: v1 - roundR, a0: 0, mx: u1 - 0.55 * roundR, my: v1 - 0.55 * roundR, kind: 'TR' };
    if (iu === 0 && iv === nv - 1) return { cx: u0 + roundR, cy: v1 - roundR, a0: 0.5 * Math.PI, mx: u0 + 0.55 * roundR, my: v1 - 0.55 * roundR, kind: 'TL' };
    return null;
  };

  for (let iu = 0; iu < nu; iu++) {
    for (let iv = 0; iv < nv; iv++) {
      if (!solid[iu][iv]) continue;

      const cCorner = cornerSpec(iu, iv);
      if (cCorner) {
        const arcSegs = 2 * M_SUB;
        const makeArc = (w) => {
          const pts = [];
          for (let k = 0; k <= arcSegs; k++) {
            const ang = cCorner.a0 + (k / arcSegs) * (Math.PI / 2);
            pts.push(addPt(cCorner.cx + roundR * Math.cos(ang), cCorner.cy + roundR * Math.sin(ang), w));
          }
          return pts;
        };
        const buildLoop = (w, arc) => {
          const arcBody = arc.slice(0, arcSegs);
          if (cCorner.kind === 'BL') {
            return [...arcBody, ...vEdge(1, 0, w).slice(0, M_SUB), ...hEdge(0, 1, w).reverse().slice(0, M_SUB)];
          }
          if (cCorner.kind === 'BR') {
            return [...arcBody, ...hEdge(nu - 1, 1, w).reverse().slice(0, M_SUB), ...vEdge(nu - 1, 0, w).reverse().slice(0, M_SUB)];
          }
          if (cCorner.kind === 'TR') {
            return [...arcBody, ...vEdge(nu - 1, nv - 1, w).reverse().slice(0, M_SUB), ...hEdge(nu - 1, nv - 1, w).slice(0, M_SUB)];
          }
          return [...arcBody, ...hEdge(0, nv - 1, w).slice(0, M_SUB), ...vEdge(1, nv - 1, w).slice(0, M_SUB)];
        };
        const arcBot = makeArc(w0);
        const arcTop = makeArc(w1);
        const loopTop = buildLoop(w1, arcTop);
        const loopBot = buildLoop(w0, arcBot);
        const midTop = addPt(cCorner.mx, cCorner.my, w1);
        const midBot = addPt(cCorner.mx, cCorner.my, w0);
        for (let i = 0; i < loopTop.length; i++) {
          const j = (i + 1) % loopTop.length;
          shell.addTri(midTop, loopTop[i], loopTop[j]);
          shell.addTri(midBot, loopBot[j], loopBot[i]);
        }
        stitchPerimeterChain(arcBot, arcTop);
        continue;
      }

      const topRing = cellOuterRing(iu, iv, w1);
      const botRing = cellOuterRing(iu, iv, w0);
      const circ = findCircleInCell(iu, iv);

      if (circ) {
        const nRing = 4 * M_SUB;
        const innerTop = [];
        const innerBot = [];
        for (let i = 0; i < nRing; i++) {
          const theta = -Math.PI * 0.75 + (i / nRing) * 2 * Math.PI;
          const pu = circ.cu + circ.r * Math.cos(theta);
          const pv = circ.cv + circ.r * Math.sin(theta);
          innerTop.push(addPt(pu, pv, w1));
          innerBot.push(addPt(pu, pv, w0));
        }
        for (let i = 0; i < nRing; i++) {
          const j = (i + 1) % nRing;
          shell.addQuad(topRing[i], topRing[j], innerTop[j], innerTop[i]);
          shell.addQuad(botRing[j], botRing[i], innerBot[i], innerBot[j]);
          shell.addQuad(innerTop[i], innerTop[j], innerBot[j], innerBot[i]);
        }
      } else {
        const cu = (U[iu] + U[iu + 1]) / 2;
        const cv = (V[iv] + V[iv + 1]) / 2;
        const midTop = addPt(cu, cv, w1);
        const midBot = addPt(cu, cv, w0);
        const nRing = topRing.length;
        for (let i = 0; i < nRing; i++) {
          const j = (i + 1) % nRing;
          shell.addTri(midTop, topRing[i], topRing[j]);
          shell.addTri(midBot, botRing[j], botRing[i]);
        }
      }

      // Perimeter walls where adjacent cell is outside or a rectangular hole
      if (iv === 0 || !solid[iu][iv - 1]) stitchPerimeterChain(hEdge(iu, iv, w0), hEdge(iu, iv, w1));
      if (iu === nu - 1 || !solid[iu + 1][iv]) stitchPerimeterChain(vEdge(iu + 1, iv, w0), vEdge(iu + 1, iv, w1));
      if (iv === nv - 1 || !solid[iu][iv + 1]) stitchPerimeterChain(hEdge(iu, iv + 1, w0).reverse(), hEdge(iu, iv + 1, w1).reverse());
      if (iu === 0 || !solid[iu - 1][iv]) stitchPerimeterChain(vEdge(iu, iv, w0).reverse(), vEdge(iu, iv, w1).reverse());
    }
  }

  shell.validateManifold();
  return shell;
}

function buildBoxShell(name, x0, y0, z0, x1, y1, z1) {
  return buildConformalPlateShell(name, {
    u0: x0, u1: x1, v0: y0, v1: y1, w0: z0, w1: z1,
  });
}

function buildHollowCylinderXShell(name, x0, x1, cy, cz, rIn, rOut, segs = 36) {
  const shell = new SolidShell(name);
  const ringIn0 = [], ringIn1 = [], ringOut0 = [], ringOut1 = [];
  for (let i = 0; i < segs; i++) {
    const a = (i / segs) * 2 * Math.PI;
    const dy = Math.cos(a), dz = Math.sin(a);
    ringIn0.push(shell.addVertex(x0, cy + rIn * dy, cz + rIn * dz));
    ringIn1.push(shell.addVertex(x1, cy + rIn * dy, cz + rIn * dz));
    ringOut0.push(shell.addVertex(x0, cy + rOut * dy, cz + rOut * dz));
    ringOut1.push(shell.addVertex(x1, cy + rOut * dy, cz + rOut * dz));
  }
  for (let i = 0; i < segs; i++) {
    const j = (i + 1) % segs;
    shell.addQuad(ringOut0[i], ringOut0[j], ringOut1[j], ringOut1[i]); // outer surface
    shell.addQuad(ringIn1[i], ringIn1[j], ringIn0[j], ringIn0[i]);     // inner bore
    shell.addQuad(ringIn0[i], ringIn0[j], ringOut0[j], ringOut0[i]);   // X=x0 cap (-X)
    shell.addQuad(ringOut1[i], ringOut1[j], ringIn1[j], ringIn1[i]);   // X=x1 cap (+X)
  }
  shell.validateManifold();
  return shell;
}

function buildHollowCylinderZShell(name, cx, cy, z0, z1, rIn, rOut, segs = 40) {
  const shell = new SolidShell(name);
  const ringIn0 = [], ringIn1 = [], ringOut0 = [], ringOut1 = [];
  for (let i = 0; i < segs; i++) {
    const a = (i / segs) * 2 * Math.PI;
    const dx = Math.cos(a), dy = Math.sin(a);
    ringIn0.push(shell.addVertex(cx + rIn * dx, cy + rIn * dy, z0));
    ringIn1.push(shell.addVertex(cx + rIn * dx, cy + rIn * dy, z1));
    ringOut0.push(shell.addVertex(cx + rOut * dx, cy + rOut * dy, z0));
    ringOut1.push(shell.addVertex(cx + rOut * dx, cy + rOut * dy, z1));
  }
  for (let i = 0; i < segs; i++) {
    const j = (i + 1) % segs;
    shell.addQuad(ringOut0[i], ringOut0[j], ringOut1[j], ringOut1[i]);
    shell.addQuad(ringIn1[i], ringIn1[j], ringIn0[j], ringIn0[i]);
    shell.addQuad(ringOut0[j], ringOut0[i], ringIn0[i], ringIn0[j]); // Z=z0 (-Z)
    shell.addQuad(ringIn1[j], ringIn1[i], ringOut1[i], ringOut1[j]); // Z=z1 (+Z)
  }
  shell.validateManifold();
  return shell;
}

/**
 * 45-degree chamfered hinge support wedge extruded along X:
 * Profile in YZ plane: (yWall, zBottom) -> (yOuter, zTop) -> (yWall, zTop)
 */
function buildGussetXShell(name, x0, x1, yWall, yOuter, zBottom, zTop) {
  const shell = new SolidShell(name);
  const p0a = shell.addVertex(x0, yWall, zBottom);
  const p0b = shell.addVertex(x0, yOuter, zTop);
  const p0c = shell.addVertex(x0, yWall, zTop);
  const p1a = shell.addVertex(x1, yWall, zBottom);
  const p1b = shell.addVertex(x1, yOuter, zTop);
  const p1c = shell.addVertex(x1, yWall, zTop);

  // Caps (+Y x +Z = +X)
  shell.addTri(p0a, p0c, p0b); // -X cap
  shell.addTri(p1a, p1b, p1c); // +X cap
  // 3 perimeter faces
  shell.addQuad(p0a, p1a, p1c, p0c); // back embedded face
  shell.addQuad(p0c, p1c, p1b, p0b); // top face
  shell.addQuad(p0b, p1b, p1a, p0a); // 45-deg sloped bottom
  shell.validateManifold();
  return shell;
}

function polySignedArea(pts) {
  let a = 0;
  for (let i = 0; i < pts.length; i++) {
    const p = pts[i], q = pts[(i + 1) % pts.length];
    a += p[0] * q[1] - q[0] * p[1];
  }
  return a * 0.5;
}

function pointInTri2D(px, py, ax, ay, bx, by, cx, cy) {
  const c1 = (bx - ax) * (py - ay) - (by - ay) * (px - ax);
  const c2 = (cx - bx) * (py - by) - (cy - by) * (px - bx);
  const c3 = (ax - cx) * (py - cy) - (ay - cy) * (px - cx);
  return c1 >= -1e-9 && c2 >= -1e-9 && c3 >= -1e-9;
}

function segIntersect2D(ax, ay, bx, by, cx, cy, dx, dy) {
  const d1 = (dx - cx) * (ay - cy) - (dy - cy) * (ax - cx);
  const d2 = (dx - cx) * (by - cy) - (dy - cy) * (bx - cx);
  const d3 = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax);
  const d4 = (bx - ax) * (dy - ay) - (by - ay) * (dx - ax);
  if (((d1 > 1e-7 && d2 < -1e-7) || (d1 < -1e-7 && d2 > 1e-7)) &&
      ((d3 > 1e-7 && d4 < -1e-7) || (d3 < -1e-7 && d4 > 1e-7))) {
    return true;
  }
  return false;
}

function pointSegDistSq(px, py, ax, ay, bx, by) {
  const vx = bx - ax, vy = by - ay;
  const len2 = vx * vx + vy * vy;
  if (len2 < 1e-12) return (px - ax) ** 2 + (py - ay) ** 2;
  const t = Math.max(0, Math.min(1, ((px - ax) * vx + (py - ay) * vy) / len2));
  const dx = px - (ax + t * vx), dy = py - (ay + t * vy);
  return dx * dx + dy * dy;
}

function pointInPoly2D(px, py, pts) {
  let inside = false;
  for (let i = 0, j = pts.length - 1; i < pts.length; j = i++) {
    const xi = Array.isArray(pts[i]) ? pts[i][0] : pts[i].x;
    const yi = Array.isArray(pts[i]) ? pts[i][1] : pts[i].y;
    const xj = Array.isArray(pts[j]) ? pts[j][0] : pts[j].x;
    const yj = Array.isArray(pts[j]) ? pts[j][1] : pts[j].y;
    if (((yi > py) !== (yj > py)) && (px < ((xj - xi) * (py - yi)) / (yj - yi) + xi)) {
      inside = !inside;
    }
  }
  return inside;
}

function inConeCCW(prev, curr, next, px, py) {
  const cross = (curr.x - prev.x) * (next.y - prev.y) - (curr.y - prev.y) * (next.x - prev.x);
  const leftPrev = (curr.x - prev.x) * (py - prev.y) - (curr.y - prev.y) * (px - prev.x) > 1e-8;
  const leftNext = (next.x - curr.x) * (py - curr.y) - (next.y - curr.y) * (px - curr.x) > 1e-8;
  if (cross >= 0) return leftPrev && leftNext; // convex CCW corner
  return leftPrev || leftNext;                  // reflex CCW corner
}

function bridgeHolesIntoOuter(outerPts, holeLists) {
  let poly = outerPts.map((p) => ({ x: p[0], y: p[1] }));
  const origOuter = outerPts;
  const holes = holeLists.map((h) => (polySignedArea(h) > 0 ? [...h].reverse() : [...h]));

  const remaining = holes.map((pts) => pts);
  while (remaining.length > 0) {
    let bestDist = Infinity, bestHoleIdx = -1, bestHVert = -1, bestPolyIdx = -1;

    for (let hi = 0; hi < remaining.length; hi++) {
      const h = remaining[hi];
      for (let hv = 0; hv < h.length; hv++) {
        const mx = h[hv][0], my = h[hv][1];
        for (let pi = 0; pi < poly.length; pi++) {
          const prev = poly[(pi - 1 + poly.length) % poly.length];
          const curr = poly[pi];
          const next = poly[(pi + 1) % poly.length];
          const ax = curr.x, ay = curr.y;
          const dist = (ax - mx) ** 2 + (ay - my) ** 2;
          if (dist >= bestDist || dist < 1e-6) continue;

          // Bridge must leave inside the solid cone at vertex pi
          if (!inConeCCW(prev, curr, next, mx, my)) continue;

          // Midpoint must lie strictly inside original outer and strictly outside all holes
          const midX = (mx + ax) * 0.5, midY = (my + ay) * 0.5;
          if (!pointInPoly2D(midX, midY, origOuter)) continue;
          if (holes.some((hh) => pointInPoly2D(midX, midY, hh))) continue;

          let blocked = false;
          for (let i = 0; i < poly.length; i++) {
            const p0 = poly[i], p1 = poly[(i + 1) % poly.length];
            const touchesA = (Math.abs(p0.x - ax) < 1e-6 && Math.abs(p0.y - ay) < 1e-6) ||
                             (Math.abs(p1.x - ax) < 1e-6 && Math.abs(p1.y - ay) < 1e-6);
            if (!touchesA) {
              if (segIntersect2D(mx, my, ax, ay, p0.x, p0.y, p1.x, p1.y) ||
                  pointSegDistSq(p0.x, p0.y, mx, my, ax, ay) < 1e-4) {
                blocked = true; break;
              }
            }
          }
          if (blocked) continue;
          for (let oi = 0; oi < remaining.length; oi++) {
            const oh = remaining[oi];
            for (let i = 0; i < oh.length; i++) {
              const q0 = oh[i], q1 = oh[(i + 1) % oh.length];
              if (oi === hi && (i === hv || (i + 1) % oh.length === hv)) continue;
              if (segIntersect2D(mx, my, ax, ay, q0[0], q0[1], q1[0], q1[1]) ||
                  pointSegDistSq(q0[0], q0[1], mx, my, ax, ay) < 1e-4) {
                blocked = true; break;
              }
            }
            if (blocked) break;
          }
          if (!blocked) {
            bestDist = dist;
            bestHoleIdx = hi;
            bestHVert = hv;
            bestPolyIdx = pi;
          }
        }
      }
    }

    if (bestHoleIdx < 0) throw new Error('Visibility bridge failed between hole and outer polygon');
    const h = remaining.splice(bestHoleIdx, 1)[0];
    const rotatedHole = [];
    for (let k = 0; k < h.length; k++) {
      const pt = h[(bestHVert + k) % h.length];
      rotatedHole.push({ x: pt[0], y: pt[1] });
    }
    const mNode = rotatedHole[0];
    const aNode = poly[bestPolyIdx];
    poly.splice(
      bestPolyIdx + 1,
      0,
      ...rotatedHole,
      { x: mNode.x, y: mNode.y },
      { x: aNode.x, y: aNode.y }
    );
  }
  return poly;
}

function earClipTriangulate(polyNodes) {
  const nodes = polyNodes.map((n, idx) => ({ ...n, origIdx: idx }));
  const tris = [];
  let guard = nodes.length * 12;

  const samePt = (a, b) => Math.abs(a.x - b.x) < 1e-6 && Math.abs(a.y - b.y) < 1e-6;

  while (nodes.length > 3 && guard-- > 0) {
    // Strip zero-length adjacent duplicates or back-and-forth hairpin bridge stubs
    let cleaned = false;
    for (let i = 0; i < nodes.length; i++) {
      const p = nodes[(i - 1 + nodes.length) % nodes.length];
      const c = nodes[i];
      const n = nodes[(i + 1) % nodes.length];
      if (samePt(c, n)) {
        nodes.splice(i, 1);
        cleaned = true;
        break;
      }
      if (samePt(p, n)) {
        nodes.splice(i, 1);
        cleaned = true;
        break;
      }
    }
    if (cleaned) continue;

    let clipped = false;
    for (let i = 0; i < nodes.length; i++) {
      const p = nodes[(i - 1 + nodes.length) % nodes.length];
      const c = nodes[i];
      const n = nodes[(i + 1) % nodes.length];
      const cross = (c.x - p.x) * (n.y - p.y) - (c.y - p.y) * (n.x - p.x);
      if (cross <= 1e-8) continue;

      let contains = false;
      for (let j = 0; j < nodes.length; j++) {
        const q = nodes[j];
        if (q === p || q === c || q === n) continue;
        if (samePt(q, p) || samePt(q, c) || samePt(q, n)) continue;
        if (pointInTri2D(q.x, q.y, p.x, p.y, c.x, c.y, n.x, n.y)) {
          contains = true;
          break;
        }
      }
      if (!contains) {
        tris.push([p, c, n]);
        nodes.splice(i, 1);
        clipped = true;
        break;
      }
    }
    if (!clipped) {
      throw new Error(`Ear-clip stuck with ${nodes.length} vertices remaining`);
    }
  }
  if (nodes.length === 3) tris.push([nodes[0], nodes[1], nodes[2]]);
  return tris;
}

function buildExtrudedPolygonShell(name, {
  outer,
  holes = [],
  w0,
  w1,
  to3D = (u, v, w) => [u, v, w],
}) {
  const shell = new SolidShell(name);
  const ccwOuter = polySignedArea(outer) < 0 ? [...outer].reverse() : [...outer];
  const cwHoles = holes.map((h) => (polySignedArea(h) > 0 ? [...h].reverse() : [...h]));

  const bridged = bridgeHolesIntoOuter(ccwOuter, cwHoles);
  const tris2d = earClipTriangulate(bridged);

  const vtx = (u, v, w) => {
    const [x, y, z] = to3D(u, v, w);
    return shell.addVertex(x, y, z);
  };

  for (const [a, b, c] of tris2d) {
    shell.addTri(vtx(a.x, a.y, w1), vtx(b.x, b.y, w1), vtx(c.x, c.y, w1));
    shell.addTri(vtx(a.x, a.y, w0), vtx(c.x, c.y, w0), vtx(b.x, b.y, w0));
  }

  for (const loop of [ccwOuter, ...cwHoles]) {
    for (let i = 0; i < loop.length; i++) {
      const p0 = loop[i], p1 = loop[(i + 1) % loop.length];
      shell.addQuad(
        vtx(p0[0], p0[1], w0),
        vtx(p1[0], p1[1], w0),
        vtx(p1[0], p1[1], w1),
        vtx(p0[0], p0[1], w1)
      );
    }
  }

  shell.validateManifold();
  return shell;
}

function makeCirclePoly(cu, cv, r, segs = 16) {
  const pts = [];
  for (let i = 0; i < segs; i++) {
    const a = (i / segs) * 2 * Math.PI;
    pts.push([cu + r * Math.cos(a), cv + r * Math.sin(a)]);
  }
  return pts;
}

function makeHorizontalStadiumPoly(uCenter, v0, v1, halfH, arcSegs = 8) {
  // Stadium slot extending horizontally along v in (u, v) plane
  const pts = [];
  for (let k = 0; k <= arcSegs; k++) {
    const a = -Math.PI / 2 + (k / arcSegs) * Math.PI;
    pts.push([uCenter - halfH * Math.sin(a), v1 - halfH + halfH * Math.cos(a)]);
  }
  for (let k = 0; k <= arcSegs; k++) {
    const a = Math.PI / 2 + (k / arcSegs) * Math.PI;
    pts.push([uCenter - halfH * Math.sin(a), v0 + halfH + halfH * Math.cos(a)]);
  }
  return pts;
}

function makeRoundedRectPoly(u0, v0, u1, v1, r, arcSegs = 10) {
  const pts = [];
  const corners = [
    { cx: u1 - r, cy: v0 + r, a0: -Math.PI / 2 },
    { cx: u1 - r, cy: v1 - r, a0: 0 },
    { cx: u0 + r, cy: v1 - r, a0: Math.PI / 2 },
    { cx: u0 + r, cy: v0 + r, a0: Math.PI },
  ];
  for (const c of corners) {
    for (let k = 0; k <= arcSegs; k++) {
      const a = c.a0 + (k / arcSegs) * (Math.PI / 2);
      pts.push([c.cx + r * Math.cos(a), c.cy + r * Math.sin(a)]);
    }
  }
  return pts;
}

function buildCornerArcShell(name, cx, cy, z0, z1, rIn, rOut, aStart, aEnd, segs = 16) {
  const shell = new SolidShell(name);
  const in0 = [], in1 = [], out0 = [], out1 = [];
  for (let i = 0; i <= segs; i++) {
    const a = aStart + (i / segs) * (aEnd - aStart);
    const ca = Math.cos(a), sa = Math.sin(a);
    in0.push(shell.addVertex(cx + rIn * ca, cy + rIn * sa, z0));
    in1.push(shell.addVertex(cx + rIn * ca, cy + rIn * sa, z1));
    out0.push(shell.addVertex(cx + rOut * ca, cy + rOut * sa, z0));
    out1.push(shell.addVertex(cx + rOut * ca, cy + rOut * sa, z1));
  }
  for (let i = 0; i < segs; i++) {
    shell.addQuad(out0[i], out0[i + 1], out1[i + 1], out1[i]); // outer curved wall
    shell.addQuad(in1[i], in1[i + 1], in0[i + 1], in0[i]);     // inner curved wall
    shell.addQuad(in1[i], out1[i], out1[i + 1], in1[i + 1]);   // top Z=z1 (+Z)
    shell.addQuad(out0[i], in0[i], in0[i + 1], out0[i + 1]);   // bottom Z=z0 (-Z)
  }
  // End caps closing the quarter-arc wedge cleanly
  shell.addQuad(in0[0], out0[0], out1[0], in1[0]);
  shell.addQuad(out0[segs], in0[segs], in1[segs], out1[segs]);
  shell.validateManifold();
  return shell;
}

function buildBaseShells({ clean = false } = {}) {
  const p = PARAMS;
  const ov = p.OVERLAP;
  const R = p.CORNER_R;
  const rIn = R - p.WALL_T;
  const shells = [];

  // 1. Curved-corner Floor plate (solid closed in Clean edition; 3 hidden weight-relief cutouts in Bus edition)
  shells.push(buildConformalPlateShell(clean ? 'base_floor_solid' : 'base_floor_plan_b', {
    u0: 0, u1: p.BOX_L, v0: 0, v1: p.BOX_W, w0: 0, w1: p.FLOOR_T, roundR: R,
    rectHoles: clean ? [] : [
      { u0: 38.0, u1: 86.0, v0: 10.0, v1: 84.0 },
      { u0: 94.0, u1: 142.0, v0: 10.0, v1: 84.0 },
      { u0: 150.0, u1: 198.0, v0: 10.0, v1: 84.0 },
    ],
  }));

  // 2. Front Straight Wall: Clean = centered 12.4 mm ESP32-CAM hole ONLY; Bus = CAM + Headlights & Front Grille
  // Basis (u=Z, v=X, w=Y) -> det = +1
  const frontZ0 = p.FLOOR_T - ov, frontZ1 = p.BASE_H;
  const frontX0 = R - ov, frontX1 = p.BOX_L - R + ov;
  if (clean) {
    shells.push(buildConformalPlateShell('front_wall_flat_cam_only', {
      u0: frontZ0, u1: frontZ1,
      v0: frontX0, v1: frontX1,
      w0: 0, w1: p.WALL_T,
      to3D: (u, v, w) => [v, w, u],
      circleHoles: [
        { cu: p.CAM_CENTER_Z, cv: p.CAM_CENTER_X, r: p.CAM_HOLE_D / 2, padU: 8.5, padV: 8.5 },
      ],
    }));
  } else {
    const frontHoles = [
      makeCirclePoly(p.CAM_CENTER_Z, p.CAM_CENTER_X, p.CAM_HOLE_D / 2, 32),
      makeCirclePoly(16.0, 24.0, 4.0, 20),
      makeCirclePoly(16.0, 183.0, 4.0, 20),
    ];
    for (const [zMid, width] of [[31.0, 34.0], [21.0, 28.0]]) {
      frontHoles.push(makeHorizontalStadiumPoly(zMid, 40.0, 40.0 + width, 1.9, 8));
      frontHoles.push(makeHorizontalStadiumPoly(zMid, 167.0 - width, 167.0, 1.9, 8));
    }
    shells.push(buildExtrudedPolygonShell('front_wall_cam_with_grille', {
      outer: [[frontZ0, frontX0], [frontZ1, frontX0], [frontZ1, frontX1], [frontZ0, frontX1]],
      holes: frontHoles,
      w0: 0,
      w1: p.WALL_T,
      to3D: (u, v, w) => [v, w, u],
    }));
  }

  // 3. Back Straight Wall: Clean = solid closed wall; Bus = GPS Pin + Waves + Tail-Lights & Speed Grille
  if (clean) {
    shells.push(buildBoxShell('back_wall_solid', frontX0, p.BOX_W - p.WALL_T, frontZ0, frontX1, p.BOX_W, frontZ1));
  } else {
    const backHoles = [];
    // Center GPS teardrop pin (u=Z, v=X)
    const gpsPin = [[11.5, 103.5]];
    for (let k = 0; k <= 14; k++) {
      const a = ((-15 + (k * 210) / 14) * Math.PI) / 180;
      gpsPin.push([26.5 + 7.2 * Math.sin(a), 103.5 + 7.2 * Math.cos(a)]);
    }
    backHoles.push(gpsPin);

    // 3 curved telemetry wave arcs on each side ((( GPS )))
    for (const [rIn, rOut, deg] of [[13.0, 16.5, 34], [20.2, 23.7, 30], [27.4, 30.9, 26]]) {
      for (const dir of [-1, 1]) {
        const arc = [];
        for (let k = 0; k <= 8; k++) {
          const a = ((-deg + (k * 2 * deg) / 8) * Math.PI) / 180;
          arc.push([24.5 + rOut * Math.sin(a), 103.5 + dir * rOut * Math.cos(a)]);
        }
        for (let k = 0; k <= 8; k++) {
          const a = ((deg - (k * 2 * deg) / 8) * Math.PI) / 180;
          arc.push([24.5 + rIn * Math.sin(a), 103.5 + dir * rIn * Math.cos(a)]);
        }
        backHoles.push(arc);
      }
    }
    // Left & Right side Bus Tail-Light beacons + 3 stepped horizontal transit speed grille slots
    backHoles.push(makeCirclePoly(24.5, 22.0, 3.8, 20));
    backHoles.push(makeCirclePoly(24.5, 185.0, 3.8, 20));
    for (const [zMid, width] of [[15.0, 22.0], [24.5, 27.0], [34.0, 32.0]]) {
      backHoles.push(makeHorizontalStadiumPoly(zMid, 31.5, 31.5 + width, 2.0, 8));
      backHoles.push(makeHorizontalStadiumPoly(zMid, 175.5 - width, 175.5, 2.0, 8));
    }
    shells.push(buildExtrudedPolygonShell('back_wall_gps_signal', {
      outer: [[frontZ0, frontX0], [frontZ1, frontX0], [frontZ1, frontX1], [frontZ0, frontX1]],
      holes: backHoles,
      w0: p.BOX_W - p.WALL_T,
      w1: p.BOX_W,
      to3D: (u, v, w) => [v, w, u],
    }));
  }

  // 4. Left Straight Wall (Y = R .. BOX_W - R) with HC-SR04 dual circular eyes
  shells.push(buildConformalPlateShell('left_wall_with_hcsr04_eyes', {
    u0: R - ov, u1: p.BOX_W - R + ov,
    v0: p.FLOOR_T - ov, v1: p.BASE_H,
    w0: 0, w1: p.WALL_T,
    to3D: (u, v, w) => [w, u, v],
    circleHoles: [
      { cu: p.US_CENTER_Y - p.US_EYE_PITCH / 2, cv: p.US_CENTER_Z, r: p.US_EYE_D / 2, padU: 10.0, padV: 10.0 },
      { cu: p.US_CENTER_Y + p.US_EYE_PITCH / 2, cv: p.US_CENTER_Z, r: p.US_EYE_D / 2, padU: 10.0, padV: 10.0 },
    ],
  }));

  // 5. Right Straight Wall (Y = R .. BOX_W - R) with RECTANGULAR USB-C hole
  shells.push(buildConformalPlateShell('right_wall_with_usbc', {
    u0: R - ov, u1: p.BOX_W - R + ov,
    v0: p.FLOOR_T - ov, v1: p.BASE_H,
    w0: p.BOX_L - p.WALL_T, w1: p.BOX_L,
    to3D: (u, v, w) => [w, u, v],
    rectHoles: [{
      u0: p.USB_CENTER_Y - p.USB_RECT_W / 2,
      u1: p.USB_CENTER_Y + p.USB_RECT_W / 2,
      v0: p.USB_CENTER_Z - p.USB_RECT_H / 2,
      v1: p.USB_CENTER_Z + p.USB_RECT_H / 2,
    }],
  }));

  // 6. 4 Curved Corner Walls (smooth R=6mm arcs connecting straight walls)
  shells.push(buildCornerArcShell('corner_bl', R, R, p.FLOOR_T - ov, p.BASE_H, rIn, R, Math.PI, 1.5 * Math.PI));
  shells.push(buildCornerArcShell('corner_br', p.BOX_L - R, R, p.FLOOR_T - ov, p.BASE_H, rIn, R, 1.5 * Math.PI, 2.0 * Math.PI));
  shells.push(buildCornerArcShell('corner_tr', p.BOX_L - R, p.BOX_W - R, p.FLOOR_T - ov, p.BASE_H, rIn, R, 0, 0.5 * Math.PI));
  shells.push(buildCornerArcShell('corner_tl', R, p.BOX_W - R, p.FLOOR_T - ov, p.BASE_H, rIn, R, 0.5 * Math.PI, Math.PI));

  // 7. Internal Breadboard Retainer Ribs (175 x 67 x 8 mm BB aligned to Right Wall)
  shells.push(buildBoxShell('bb_front_rib', p.BB_X0, p.BB_Y0 - 1.4, p.FLOOR_T - ov, p.BB_X0 + p.BB_BAY_L, p.BB_Y0, p.FLOOR_T + 5.5));
  shells.push(buildBoxShell('bb_left_stop', p.BB_X0 - 1.4, p.BB_Y0 - 1.4, p.FLOOR_T - ov, p.BB_X0, p.BB_Y0 + p.BB_BAY_W, p.FLOOR_T + 5.5));

  // 8. HC-SR04 PCB bottom cradle ledge behind Left Wall
  shells.push(buildBoxShell(
    'hcsr04_cradle',
    p.WALL_T - ov, p.US_CENTER_Y - 23.0, p.FLOOR_T - ov,
    p.WALL_T + 4.8, p.US_CENTER_Y + 23.0, p.US_CENTER_Z - 11.5
  ));

  // 9. ESP32-CAM vertical PCB guide rails (left & right of 27mm PCB)
  shells.push(buildBoxShell('cam_rail_l', p.CAM_CENTER_X - 15.2, p.WALL_T - ov, p.FLOOR_T - ov, p.CAM_CENTER_X - 13.8, p.WALL_T + 6.0, p.FLOOR_T + 28.0));
  shells.push(buildBoxShell('cam_rail_r', p.CAM_CENTER_X + 13.8, p.WALL_T - ov, p.FLOOR_T - ov, p.CAM_CENTER_X + 15.2, p.WALL_T + 6.0, p.FLOOR_T + 28.0));

  return shells;
}

function buildLidShells(forPrint = true, { clean = false } = {}) {
  const p = PARAMS;
  const ov = p.OVERLAP;
  const R = p.CORNER_R;
  const shells = [];

  // 1. Solid Curved-Corner Top Lid (Clean = Buzzer holes only; Bus = Buzzer holes + Bus Stencil cutouts)
  const lidHoles = [];
  for (let row = -2; row <= 2; row++) {
    for (let col = -2; col <= 2; col++) {
      if (Math.abs(row) + Math.abs(col) <= 3) {
        lidHoles.push(makeCirclePoly(
          p.BUZ_CENTER_X + col * p.BUZ_PITCH,
          p.BUZ_CENTER_Y + row * p.BUZ_PITCH,
          p.BUZ_HOLE_D / 2,
          12
        ));
      }
    }
  }

  if (!clean) {
    // Bus Windows, Boarding Door, Speed Stripe, Sloped Front Windshield, Headlight
    lidHoles.push([[56.0, 48.0], [76.0, 48.0], [76.0, 72.0], [56.0, 72.0]]);
    lidHoles.push([[82.0, 48.0], [104.0, 48.0], [104.0, 72.0], [82.0, 72.0]]);
    lidHoles.push([[110.0, 48.0], [132.0, 48.0], [132.0, 72.0], [110.0, 72.0]]);
    lidHoles.push([[137.0, 27.0], [147.0, 27.0], [147.0, 72.0], [137.0, 72.0]]);
    lidHoles.push([[56.0, 38.0], [132.0, 38.0], [132.0, 43.0], [56.0, 43.0]]);
    lidHoles.push([[153.0, 44.0], [181.5, 44.0], [168.5, 72.0], [153.0, 72.0]]);
    lidHoles.push([[182.0, 25.0], [188.0, 25.0], [188.0, 31.0], [182.0, 31.0]]);

    // Bus Roof & Front Nose Contour Groove Slots (gives crisp outer bus silhouette without open gaps!)
    lidHoles.push([[54.0, 75.0], [167.0, 75.0], [167.0, 78.2], [54.0, 78.2]]);
    lidHoles.push([[171.0, 74.0], [174.2, 74.0], [190.5, 42.5], [187.0, 42.5]]);

    // 2 C-Shaped Bus Wheel Arch Slots + Center Wheel Hubs (surrounding lid stays solid!)
    for (const wx of [84.0, 166.0]) {
      lidHoles.push(makeCirclePoly(wx, 21.0, 4.6, 18));
      const archPts = [];
      for (let k = 0; k <= 16; k++) {
        const a = ((195 - (k * 210) / 16) * Math.PI) / 180;
        archPts.push([wx + 14.4 * Math.cos(a), 21.0 + 14.4 * Math.sin(a)]);
      }
      for (let k = 0; k <= 16; k++) {
        const a = ((-15 + (k * 210) / 16) * Math.PI) / 180;
        archPts.push([wx + 11.0 * Math.cos(a), 21.0 + 11.0 * Math.sin(a)]);
      }
      lidHoles.push(archPts);
    }
  }

  shells.push(buildExtrudedPolygonShell(clean ? 'lid_solid_buzzer_only' : 'lid_solid_with_bus_stencil', {
    outer: makeRoundedRectPoly(0, 0, p.BOX_L, p.BOX_W, R, 10),
    holes: lidHoles,
    w0: p.BASE_H,
    w1: p.BASE_H + p.LID_T,
  }));

  // 2. Underside Curved Inner Alignment Lip (3.0 mm deep + 4 friction press-nubs so lid stays snug!)
  const inset = p.WALL_T + p.FIT_CLEAR;
  const lx0 = inset, ly0 = inset, lx1 = p.BOX_L - inset, ly1 = p.BOX_W - inset;
  const rimT = 1.4;
  const rLipOut = R - inset;
  const rLipIn = rLipOut - rimT;
  const lipZ0 = p.BASE_H - 3.0;
  const lipZ1 = p.BASE_H + ov;
  shells.push(buildBoxShell('lid_lip_front', lx0 + rLipOut - ov, ly0, lipZ0, lx1 - rLipOut + ov, ly0 + rimT, lipZ1));
  shells.push(buildBoxShell('lid_lip_back', lx0 + rLipOut - ov, ly1 - rimT, lipZ0, lx1 - rLipOut + ov, ly1, lipZ1));
  shells.push(buildBoxShell('lid_lip_left', lx0, ly0 + rLipOut - ov, lipZ0, lx0 + rimT, ly1 - rLipOut + ov, lipZ1));
  shells.push(buildBoxShell('lid_lip_right', lx1 - rimT, ly0 + rLipOut - ov, lipZ0, lx1, ly1 - rLipOut + ov, lipZ1));
  shells.push(buildCornerArcShell('lip_bl', lx0 + rLipOut, ly0 + rLipOut, lipZ0, lipZ1, rLipIn, rLipOut, Math.PI, 1.5 * Math.PI, 12));
  shells.push(buildCornerArcShell('lip_br', lx1 - rLipOut, ly0 + rLipOut, lipZ0, lipZ1, rLipIn, rLipOut, 1.5 * Math.PI, 2.0 * Math.PI, 12));
  shells.push(buildCornerArcShell('lip_tr', lx1 - rLipOut, ly1 - rLipOut, lipZ0, lipZ1, rLipIn, rLipOut, 0, 0.5 * Math.PI, 12));
  shells.push(buildCornerArcShell('lip_tl', lx0 + rLipOut, ly1 - rLipOut, lipZ0, lipZ1, rLipIn, rLipOut, 0.5 * Math.PI, Math.PI, 12));

  // 4 subtle friction press-nubs (0.26 mm proud across 0.22 mm gap) so lid never falls off on a moving bus
  for (const [idx, nx] of [50.0, 145.0].entries()) {
    shells.push(buildBoxShell(`lid_nub_f_${idx}`, nx, p.WALL_T - 0.04, p.BASE_H - 2.4, nx + 12.0, ly0 + ov, p.BASE_H - 1.0));
    shells.push(buildBoxShell(`lid_nub_b_${idx}`, nx, ly1 - ov, p.BASE_H - 2.4, nx + 12.0, p.BOX_W - p.WALL_T + 0.04, p.BASE_H - 1.0));
  }

  // 3. Underside Buzzer Retaining Collar
  shells.push(buildHollowCylinderZShell(
    'lid_buzzer_collar', p.BUZ_CENTER_X, p.BUZ_CENTER_Y, p.BASE_H - 4.2, p.BASE_H + ov, 12.2, 13.5
  ));

  // 4. Underside NEO-6M GPS 25x25 mm Ceramic Antenna Holder Frame (Left-Front bay)
  const gx0 = 2.6, gy0 = 10.0, gWall = 1.4, gIn = 25.8, gz0 = p.BASE_H - 4.0, gz1 = p.BASE_H + ov;
  shells.push(buildBoxShell('gps_f', gx0, gy0, gz0, gx0 + gIn + 2 * gWall, gy0 + gWall, gz1));
  shells.push(buildBoxShell('gps_b', gx0, gy0 + gIn + gWall, gz0, gx0 + gIn + 2 * gWall, gy0 + gIn + 2 * gWall, gz1));
  shells.push(buildBoxShell('gps_l', gx0, gy0 + gWall - ov, gz0, gx0 + gWall, gy0 + gIn + gWall + ov, gz1));
  shells.push(buildBoxShell('gps_r', gx0 + gIn + gWall, gy0 + gWall - ov, gz0, gx0 + gIn + 2 * gWall, gy0 + gIn + gWall + ov, gz1));

  if (forPrint) {
    // Flip lid upside down around X so the flat outer face sits on Z = 0 print bed (0 supports)
    const maxZ = p.BASE_H + p.LID_T;
    for (const s of shells) {
      s.verts = s.verts.map(([x, y, z]) => [x, p.BOX_W - y, maxZ - z]);
      s.validateManifold();
    }
  }

  return shells;
}

function writeBinaryStl(filePath, headerText, shells) {
  let totalTris = 0;
  let totalVolMm3 = 0;
  for (const s of shells) {
    totalTris += s.tris.length;
    totalVolMm3 += s.validateManifold().volumeMm3;
  }

  const buf = Buffer.alloc(84 + totalTris * 50);
  const hdr = Buffer.from(headerText.slice(0, 79), 'ascii');
  hdr.copy(buf, 0);
  buf.writeUInt32LE(totalTris, 80);

  let min = [Infinity, Infinity, Infinity];
  let max = [-Infinity, -Infinity, -Infinity];
  let offset = 84;

  for (const s of shells) {
    for (const [ia, ib, ic] of s.tris) {
      const a = s.verts[ia], b = s.verts[ib], c = s.verts[ic];
      for (const v of [a, b, c]) {
        if (v[0] < min[0]) min[0] = v[0];
        if (v[1] < min[1]) min[1] = v[1];
        if (v[2] < min[2]) min[2] = v[2];
        if (v[0] > max[0]) max[0] = v[0];
        if (v[1] > max[1]) max[1] = v[1];
        if (v[2] > max[2]) max[2] = v[2];
      }
      const ux = b[0] - a[0], uy = b[1] - a[1], uz = b[2] - a[2];
      const vx = c[0] - a[0], vy = c[1] - a[1], vz = c[2] - a[2];
      let nx = uy * vz - uz * vy;
      let ny = uz * vx - ux * vz;
      let nz = ux * vy - uy * vx;
      const len = Math.hypot(nx, ny, nz) || 1;
      nx /= len; ny /= len; nz /= len;

      buf.writeFloatLE(nx, offset); offset += 4;
      buf.writeFloatLE(ny, offset); offset += 4;
      buf.writeFloatLE(nz, offset); offset += 4;
      for (const v of [a, b, c]) {
        buf.writeFloatLE(v[0], offset); offset += 4;
        buf.writeFloatLE(v[1], offset); offset += 4;
        buf.writeFloatLE(v[2], offset); offset += 4;
      }
      buf.writeUInt16LE(0, offset); offset += 2;
    }
  }

  fs.writeFileSync(filePath, buf);
  return { totalTris, byteSize: buf.length, volumeCm3: totalVolMm3 / 1000, min, max };
}

function crc32(buf) {
  let crc = 0xffffffff;
  for (let i = 0; i < buf.length; i++) {
    crc ^= buf[i];
    for (let j = 0; j < 8; j++) {
      crc = (crc >>> 1) ^ (crc & 1 ? 0xedb88320 : 0);
    }
  }
  return (crc ^ 0xffffffff) >>> 0;
}

function writeZipArchive(zipPath, entries) {
  const localParts = [];
  const centralParts = [];
  let offset = 0;

  for (const { name, data } of entries) {
    const nameBuf = Buffer.from(name, 'utf8');
    const comp = zlib.deflateRawSync(data);
    const sum = crc32(data);

    const localHdr = Buffer.alloc(30);
    localHdr.writeUInt32LE(0x04034b50, 0);
    localHdr.writeUInt16LE(20, 4);
    localHdr.writeUInt16LE(0, 6);
    localHdr.writeUInt16LE(8, 8); // deflate
    localHdr.writeUInt16LE(0, 10);
    localHdr.writeUInt16LE(0, 12);
    localHdr.writeUInt32LE(sum, 14);
    localHdr.writeUInt32LE(comp.length, 18);
    localHdr.writeUInt32LE(data.length, 22);
    localHdr.writeUInt16LE(nameBuf.length, 26);
    localHdr.writeUInt16LE(0, 28);

    const centralHdr = Buffer.alloc(46);
    centralHdr.writeUInt32LE(0x02014b50, 0);
    centralHdr.writeUInt16LE(20, 4);
    centralHdr.writeUInt16LE(20, 6);
    centralHdr.writeUInt16LE(0, 8);
    centralHdr.writeUInt16LE(8, 10);
    centralHdr.writeUInt16LE(0, 12);
    centralHdr.writeUInt16LE(0, 14);
    centralHdr.writeUInt32LE(sum, 16);
    centralHdr.writeUInt32LE(comp.length, 20);
    centralHdr.writeUInt32LE(data.length, 24);
    centralHdr.writeUInt16LE(nameBuf.length, 28);
    centralHdr.writeUInt16LE(0, 30);
    centralHdr.writeUInt16LE(0, 32);
    centralHdr.writeUInt16LE(0, 34);
    centralHdr.writeUInt16LE(0, 36);
    centralHdr.writeUInt32LE(0, 38);
    centralHdr.writeUInt32LE(offset, 42);

    localParts.push(localHdr, nameBuf, comp);
    centralParts.push(centralHdr, nameBuf);
    offset += localHdr.length + nameBuf.length + comp.length;
  }

  const centralBuf = Buffer.concat(centralParts);
  const eocd = Buffer.alloc(22);
  eocd.writeUInt32LE(0x06054b50, 0);
  eocd.writeUInt16LE(0, 4);
  eocd.writeUInt16LE(0, 6);
  eocd.writeUInt16LE(entries.length, 8);
  eocd.writeUInt16LE(entries.length, 10);
  eocd.writeUInt32LE(centralBuf.length, 12);
  eocd.writeUInt32LE(offset, 16);
  eocd.writeUInt16LE(0, 20);

  fs.writeFileSync(zipPath, Buffer.concat([...localParts, centralBuf, eocd]));
}

function buildEdition({ clean, baseFileName, lidFileName, settingsFileName, zipFileName, label }) {
  const baseShells = buildBaseShells({ clean });
  const lidShells = buildLidShells(true, { clean });

  const basePath = path.join(OUT_DIR, baseFileName);
  const lidPath = path.join(OUT_DIR, lidFileName);

  const baseStats = writeBinaryStl(basePath, `SISTCAP ${label} Base`, baseShells);
  const lidStats = writeBinaryStl(lidPath, `SISTCAP ${label} Lid`, lidShells);
  const totalCm3 = baseStats.volumeCm3 + lidStats.volumeCm3;
  const estGrams = Math.round(totalCm3 * 1.24 * 0.94); // 1.24 g/cm3 PLA density with ~20% infill in ribs
  const estInrLow = estGrams * 5;
  const estInrHigh = estGrams * 8;
  const estFilamentInr = Math.round(estGrams * 1.0); // ~Rs 1000/kg PLA spool

  const settingsText = `SISTCAP BUS SAFETY HARDWARE ENCLOSURE (${label.toUpperCase()}) -- 3D PRINT INSTRUCTIONS
================================================================================

Included Files (Empty Printable Case ONLY -- No Electronics Inside):
  1. ${baseFileName}   (Print open-side UP -- 0 supports needed)
  2. ${lidFileName}    (Already flipped top-face DOWN -- 0 supports needed)

Estimated Material & Cost (PLA @ 1.24 g/cm3):
  - Base Volume / Weight : ${baseStats.volumeCm3.toFixed(1)} cm3 (~${Math.round(baseStats.volumeCm3 * 1.24 * 0.94)} g)
  - Lid Volume / Weight  : ${lidStats.volumeCm3.toFixed(1)} cm3 (~${Math.round(lidStats.volumeCm3 * 1.24 * 0.94)} g)
  - Total Filament       : ~${estGrams} g (~${totalCm3.toFixed(1)} cm3)
  - College Lab Filament : ~Rs ${estFilamentInr} (raw spool cost @ Rs 1,000/kg)
  - Chennai Print Shop   : ~Rs ${estInrLow} - Rs ${estInrHigh} (standard Rs 5-8/g PLA rate)

Recommended Slicer Settings (Cura / PrusaSlicer / Bambu Studio):
  - Material         : PLA (lightest & lowest cost; PETG optional for hot bus dash)
  - Layer Height     : 0.24 mm (or 0.28 mm Draft to reduce shop time/cost)
  - Wall Loops       : 4 perimeters (1.4 mm solid walls) + 4 Top/Bottom layers
  - Infill           : 15% Gyroid or Lightning
  - Supports         : NONE (0 supports needed)
  - Units            : Millimeters (mm)

Hardware Fit Specs (${label}):
  - Breadboard Bay   : 176.4 x 68.4 mm (fits your 175 x 67 x 8 mm breadboard)
  - Upright Wire Room: 44.0 mm inner height (36.0 mm strictly above breadboard)
  - Left End Cutout  : HC-SR04 dual 16.6 mm eyes (26 mm pitch)
  - Right End Cutout : 18.0 x 13.0 mm rectangular USB-C opening (opposite eyes)
  - Front Wall       : ${clean ? 'Smooth flat wall with centered 12.4 mm ESP32-CAM hole ONLY' : 'Centered 12.4 mm ESP32-CAM hole + symmetric Bus Headlights & Front Grille vents'}
  - Back Wall        : ${clean ? 'Solid flat closed wall (0 cutouts)' : 'Centered GPS Pin + Waves + Left/Right Bus Tail-Light & Speed Grille vents'}
  - Floor            : ${clean ? 'Solid flat closed floor (0 cutouts)' : '3 hidden floor cutouts under breadboard for low weight'}
  - Top Lid          : ${clean ? 'Solid 1.2 mm snug lid with 21 buzzer holes + GPS frame ONLY' : 'Solid 1.2 mm snug lid with Transit Bus stencil + 21 buzzer holes + GPS frame'}
`;

  const settingsPath = path.join(OUT_DIR, settingsFileName);
  fs.writeFileSync(settingsPath, settingsText, 'utf8');

  const zipPath = path.join(OUT_DIR, zipFileName);
  writeZipArchive(zipPath, [
    { name: baseFileName, data: fs.readFileSync(basePath) },
    { name: lidFileName, data: fs.readFileSync(lidPath) },
    { name: settingsFileName, data: fs.readFileSync(settingsPath) },
  ]);

  const assembledLidShells = buildLidShells(false, { clean });
  const assembledLidTmp = path.join(OUT_DIR, `.tmp_${clean ? 'clean_' : ''}assembled_lid.stl`);
  writeBinaryStl(assembledLidTmp, `SISTCAP ${label} Lid Assembled`, assembledLidShells);
  const assembledLidBuf = fs.readFileSync(assembledLidTmp);
  fs.unlinkSync(assembledLidTmp);

  return {
    baseStlBuffer: fs.readFileSync(basePath),
    assembledLidStlBuffer: assembledLidBuf,
    printLidStlBuffer: fs.readFileSync(lidPath),
    zipBuffer: fs.readFileSync(zipPath),
    zipPath,
    zipName: zipFileName,
    baseStats,
    lidStats,
    totalCm3,
    estGrams,
    estInrLow,
    estInrHigh,
    estFilamentInr,
  };
}

function main() {
  fs.mkdirSync(OUT_DIR, { recursive: true });

  const busEdition = buildEdition({
    clean: false,
    baseFileName: 'sistcap_case_base.stl',
    lidFileName: 'sistcap_case_lid.stl',
    settingsFileName: 'PRINT_SETTINGS.txt',
    zipFileName: 'sistcap_3d_print_pack.zip',
    label: 'Bus Cutout Edition',
  });

  const cleanEdition = buildEdition({
    clean: true,
    baseFileName: 'sistcap_case_clean_base.stl',
    lidFileName: 'sistcap_case_clean_lid.stl',
    settingsFileName: 'CLEAN_PRINT_SETTINGS.txt',
    zipFileName: 'sistcap_3d_print_pack_clean.zip',
    label: 'Clean Plain (Holes Only) Edition',
  });

  const previewHtmlPath = path.join(__dirname, 'case_preview.html');
  generatePreviewHtml({
    outHtmlPath: previewHtmlPath,
    params: PARAMS,
    busEdition,
    cleanEdition,
  });

  for (const [tag, ed] of [['Bus Edition  ', busEdition], ['Clean Edition', cleanEdition]]) {
    console.log(`=== SISTCAP 3D Enclosure Mesh Verification (${tag.trim()}) ===`);
    console.log(`  Base STL : ${ed.baseStats.totalTris} tris, ${ed.baseStats.byteSize} bytes, ${ed.baseStats.volumeCm3.toFixed(1)} cm3`);
    console.log(`  Lid STL  : ${ed.lidStats.totalTris} tris, ${ed.lidStats.byteSize} bytes, ${ed.lidStats.volumeCm3.toFixed(1)} cm3`);
    console.log(`  Filament : ~${ed.estGrams} g PLA (${ed.totalCm3.toFixed(1)} cm3) -> Lab raw ~Rs ${ed.estFilamentInr} | Shop ~Rs ${ed.estInrLow}-${ed.estInrHigh}`);
    console.log(`  ZIP Pack : ${ed.zipPath} (${fs.statSync(ed.zipPath).size} bytes)`);
  }
  console.log(`Preview  : ${previewHtmlPath} (${fs.statSync(previewHtmlPath).size} bytes)`);
}

main();
