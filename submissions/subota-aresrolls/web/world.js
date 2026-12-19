(function () {
  'use strict';

  const SIZE = 10000;
  const BUCKET = 500;
  const BN = SIZE / BUCKET;
  const TREE_CELL = 50;
  const TAU = Math.PI * 2;

  const buckets = [];
  for (let i = 0; i < BN * BN; i++) buckets.push([]);
  let stamp = 0;

  const town = { x0: 2400, y0: 2300, x1: 4200, y1: 3900 };
  const reactor = { x0: 4880, y0: 4480, x1: 5520, y1: 5170 };
  const redForest = { x: 4050, y: 5350, rx: 720, ry: 560 };
  const pond = { x0: 5640, y0: 4420, x1: 6280, y1: 5380 };

  const roads = [
    { w: 14, pts: [[0, 3100], [2400, 3100]] },
    { w: 14, pts: [[4200, 3100], [4700, 3900], [5050, 4480]] },
    { w: 14, pts: [[3300, 0], [3300, 2300]] },
    { w: 14, pts: [[5200, 5170], [5300, 6400], [5000, 8000], [5200, 10000]] },
    { w: 14, pts: [[4200, 2700], [6000, 2300], [7600, 2250], [10000, 1900]] },
    { w: 14, pts: [[0, 7700], [2600, 7500], [5000, 8000], [7600, 8300], [10000, 8600]] },
    { w: 9, pts: [[1300, 1300], [1500, 2200], [1400, 3100]] },
    { w: 9, pts: [[8800, 5200], [8500, 3600], [8100, 2180]] }
  ];
  const rail = [[0, 6250], [3000, 6150], [4500, 5700], [5000, 5170]];

  const villages = [
    { name: 'Vilshany', x: 1200, y: 7480 },
    { name: 'Staryi Brid', x: 7950, y: 2100 },
    { name: 'Zelenyi Hai', x: 4720, y: 8230 },
    { name: 'Krynytsia', x: 8600, y: 8650 },
    { name: 'Lypivka', x: 1300, y: 1250 },
    { name: 'Lisove', x: 8800, y: 5250 }
  ];

  const sites = window.Subota.data.sites;

  const landmarks = [
    { name: 'the Reactor', x: 5200, y: 4820, r: 650 },
    { name: 'the Red Forest', x: redForest.x, y: redForest.y, r: 800 },
    { name: 'Atomhrad town', x: 3300, y: 3100, r: 1100 },
    { name: 'the cooling pond', x: 5960, y: 4900, r: 600 },
    { name: 'the Ferris wheel', x: 3900, y: 3400, r: 250 }
  ];
  for (const v of villages) landmarks.push({ name: v.name + ' village', x: v.x, y: v.y, r: 600 });

  function hash(a, b, c) {
    let h = (Math.imul(a | 0, 374761393) + Math.imul(b | 0, 668265263) + Math.imul(c | 0, 2147483647)) | 0;
    h = Math.imul(h ^ (h >>> 13), 1274126177);
    h ^= h >>> 16;
    return h >>> 0;
  }

  function rnd(a, b, c) {
    return hash(a, b, c) / 4294967296;
  }

  function noise(x, y, scale, salt) {
    const fx = x / scale;
    const fy = y / scale;
    const ix = Math.floor(fx);
    const iy = Math.floor(fy);
    const tx = fx - ix;
    const ty = fy - iy;
    const sx = tx * tx * (3 - 2 * tx);
    const sy = ty * ty * (3 - 2 * ty);
    const a = rnd(ix, iy, salt);
    const b = rnd(ix + 1, iy, salt);
    const c = rnd(ix, iy + 1, salt);
    const d = rnd(ix + 1, iy + 1, salt);
    return a + (b - a) * sx + (c - a) * sy + (a - b - c + d) * sx * sy;
  }

  function riverX(y) {
    return 7300 + 520 * Math.sin(y / 1400) + 170 * Math.sin(y / 370 + 1);
  }

  function segDist(px, py, ax, ay, bx, by) {
    const dx = bx - ax;
    const dy = by - ay;
    const l = dx * dx + dy * dy;
    let t = l > 0 ? ((px - ax) * dx + (py - ay) * dy) / l : 0;
    t = t < 0 ? 0 : t > 1 ? 1 : t;
    const qx = ax + dx * t - px;
    const qy = ay + dy * t - py;
    return Math.sqrt(qx * qx + qy * qy);
  }

  function polyDist(pts, x, y) {
    let m = 1e9;
    for (let i = 0; i + 1 < pts.length; i++) {
      const d = segDist(x, y, pts[i][0], pts[i][1], pts[i + 1][0], pts[i + 1][1]);
      if (d < m) m = d;
    }
    return m;
  }

  function roadDist(x, y) {
    let m = polyDist(rail, x, y);
    for (const r of roads) {
      const d = polyDist(r.pts, x, y);
      if (d < m) m = d;
    }
    return m;
  }

  function inRect(r, x, y, pad) {
    return x > r.x0 - pad && x < r.x1 + pad && y > r.y0 - pad && y < r.y1 + pad;
  }

  function inRedForest(x, y) {
    const dx = (x - redForest.x) / redForest.rx;
    const dy = (y - redForest.y) / redForest.ry;
    return dx * dx + dy * dy;
  }

  function add(item) {
    const bx0 = Math.max(0, Math.floor(item.x0 / BUCKET));
    const by0 = Math.max(0, Math.floor(item.y0 / BUCKET));
    const bx1 = Math.min(BN - 1, Math.floor(item.x1 / BUCKET));
    const by1 = Math.min(BN - 1, Math.floor(item.y1 / BUCKET));
    item.stamp = 0;
    for (let by = by0; by <= by1; by++) for (let bx = bx0; bx <= bx1; bx++) buckets[by * BN + bx].push(item);
  }

  function hitsSolid(x, y, pad) {
    const bx = Math.floor(x / BUCKET);
    const by = Math.floor(y / BUCKET);
    if (bx < 0 || by < 0 || bx >= BN || by >= BN) return false;
    const list = buckets[by * BN + bx];
    for (const it of list) {
      if (!it.solid) continue;
      if (x > it.x0 - pad && x < it.x1 + pad && y > it.y0 - pad && y < it.y1 + pad) return true;
    }
    return false;
  }

  function building(x, y, w, h, tone, seed) {
    add({ kind: 'b', solid: true, x0: x, y0: y, x1: x + w, y1: y + h, x, y, w, h, tone, seed, z: 3 });
  }

  function buildTown() {
    add({ kind: 'paving', x0: town.x0, y0: town.y0, x1: town.x1, y1: town.y1, z: 0 });
    for (let gy = 0; gy < 8; gy++) {
      for (let gx = 0; gx < 9; gx++) {
        const ox = town.x0 + gx * 200 + 18;
        const oy = town.y0 + gy * 200 + 18;
        const h = hash(gx, gy, 11);
        add({ kind: 'yard', x0: ox, y0: oy, x1: ox + 164, y1: oy + 164, z: 1 });
        if (gx === 7 && gy === 5) {
          add({ kind: 'wheel', solid: true, x0: ox + 30, y0: oy + 20, x1: ox + 150, y1: oy + 150, x: ox + 82, y: oy + 82, z: 4 });
          continue;
        }
        if (gx === 6 && gy === 5) {
          building(ox + 22, oy + 40, 120, 84, 2, h);
          building(ox + 52, oy + 18, 60, 22, 2, h + 1);
          continue;
        }
        if (gx === 0 && gy === 7) {
          add({ kind: 'stadium', solid: true, x0: ox + 6, y0: oy + 26, x1: ox + 158, y1: oy + 138, z: 2 });
          continue;
        }
        const k = h % 7;
        const t = (h >>> 8) % 3;
        if (k <= 1) {
          building(ox + 10, oy + 8, 144, 28, t, h);
          building(ox + 10, oy + 128, 144, 28, t, h + 3);
        } else if (k === 2) {
          building(ox + 8, oy + 8, 28, 148, t, h);
          building(ox + 50, oy + 128, 106, 28, t, h + 3);
        } else if (k === 3) {
          building(ox + 14, oy + 14, 46, 46, t, h);
          building(ox + 104, oy + 104, 46, 46, t, h + 3);
        } else if (k === 4) {
          building(ox + 22, oy + 30, 26, 104, 1, h);
          building(ox + 116, oy + 30, 26, 104, 1, h + 3);
          building(ox + 48, oy + 68, 68, 26, 1, h + 5);
        } else if (k === 5) {
          building(ox + 128, oy + 8, 28, 148, t, h);
          building(ox + 8, oy + 8, 106, 28, t, h + 3);
        }
      }
    }
  }

  function buildVillages() {
    villages.forEach((v, vi) => {
      for (let i = 0; i < 16; i++) {
        const a = rnd(vi, i, 21) * TAU;
        const d = 40 + rnd(vi, i, 22) * 230;
        const x = v.x + Math.cos(a) * d;
        const y = v.y + Math.sin(a) * d * 0.7;
        if (roadDist(x, y) < 22) continue;
        if (Math.abs(x - riverX(y)) < 130) continue;
        const rot = (rnd(vi, i, 23) - 0.5) * 0.9;
        add({ kind: 'house', solid: true, x0: x - 13, y0: y - 13, x1: x + 13, y1: y + 13, x, y, rot, tone: hash(vi, i, 24) % 3, z: 3 });
        if (rnd(vi, i, 25) < 0.6) {
          const gx = x + Math.cos(rot + 1.57) * 26;
          const gy = y + Math.sin(rot + 1.57) * 26;
          add({ kind: 'plot', x0: gx - 16, y0: gy - 16, x1: gx + 16, y1: gy + 16, x: gx, y: gy, rot, z: 1 });
        }
      }
    });
  }

  function buildFields() {
    for (let gy = 0; gy < 10; gy++) {
      for (let gx = 0; gx < 10; gx++) {
        const h = hash(gx, gy, 31);
        if (h % 5 > 1) continue;
        const x = 200 + gx * 420 + (h >>> 4) % 60;
        const y = 5900 + gy * 400 + (h >>> 10) % 60;
        const w = 220 + (h >>> 14) % 150;
        const hh = 160 + (h >>> 18) % 170;
        if (x + w > 4400 || y + hh > 9800) continue;
        if (roadDist(x + w / 2, y + hh / 2) < Math.max(w, hh) * 0.75) continue;
        add({ kind: 'field', x0: x, y0: y, x1: x + w, y1: y + hh, tone: (h >>> 22) % 3, vertical: ((h >>> 25) & 1) === 1, z: 0 });
      }
    }
  }

  function buildPonds() {
    add({ kind: 'cooling', solid: true, x0: pond.x0, y0: pond.y0, x1: pond.x1, y1: pond.y1, z: 1 });
    for (let i = 0; i < 26; i++) {
      const x = 5800 + rnd(i, 1, 41) * 3900;
      const y = 5700 + rnd(i, 2, 41) * 4000;
      const rx = 40 + rnd(i, 3, 41) * 90;
      const ry = 26 + rnd(i, 4, 41) * 60;
      if (Math.abs(x - riverX(y)) < 160 + rx) continue;
      if (roadDist(x, y) < rx + 20) continue;
      add({ kind: 'swamp', solid: true, x0: x - rx, y0: y - ry, x1: x + rx, y1: y + ry, x, y, rx, ry, rot: rnd(i, 5, 41) * 3, z: 1 });
    }
  }

  function buildReactor() {
    add({ kind: 'reactor', solid: true, x0: reactor.x0, y0: reactor.y0, x1: reactor.x1, y1: reactor.y1, z: 3 });
  }

  const pylons = [];
  function buildPylons() {
    const ax = 5500;
    const ay = 4560;
    const bx = 9900;
    const by = 900;
    const n = 22;
    for (let i = 0; i <= n; i++) {
      const x = ax + (bx - ax) * i / n;
      const y = ay + (by - ay) * i / n;
      pylons.push([x, y]);
      add({ kind: 'pylon', x0: x - 12, y0: y - 12, x1: x + 12, y1: y + 12, x, y, z: 5 });
    }
    add({ kind: 'wires', x0: ax, y0: by, x1: bx, y1: ay, z: 4, wide: true });
  }

  function buildDebris() {
    for (let gy = 0; gy < 40; gy++) {
      for (let gx = 0; gx < 40; gx++) {
        const h = hash(gx, gy, 51);
        if (h % 3 !== 0) continue;
        const x = gx * 250 + 30 + (h >>> 4) % 190;
        const y = gy * 250 + 30 + (h >>> 12) % 190;
        if (inRect(town, x, y, 30) || inRect(reactor, x, y, 30) || inRect(pond, x, y, 30)) continue;
        if (Math.abs(x - riverX(y)) < 130) continue;
        if (hitsSolid(x, y, 20)) continue;
        const near = roadDist(x, y);
        let type = (h >>> 20) % 5;
        if (near < 10) continue;
        if (near < 40) type = (h >>> 20) % 2 === 0 ? 5 : 6;
        add({ kind: 'debris', x0: x - 14, y0: y - 14, x1: x + 14, y1: y + 14, x, y, type, rot: ((h >>> 24) & 255) / 255 * TAU, z: 2 });
      }
    }
  }

  buildTown();
  buildReactor();
  buildPonds();
  buildVillages();
  buildFields();
  buildPylons();
  buildDebris();

  const treeCache = new Map();

  function treesFor(cx, cy) {
    const key = cy * 256 + cx;
    let list = treeCache.get(key);
    if (list) return list;
    list = [];
    const wx = cx * TREE_CELL;
    const wy = cy * TREE_CELL;
    const mx = wx + TREE_CELL / 2;
    const my = wy + TREE_CELL / 2;
    const red = inRedForest(mx, my);
    let dens = noise(mx, my, 620, 61);
    let count = dens < 0.42 ? 0 : dens < 0.58 ? 1 : dens < 0.74 ? 2 : 3;
    if (red < 1) count = red < 0.7 ? 4 : 3;
    if (inRect(town, mx, my, 0)) count = rnd(cx, cy, 62) < 0.25 ? 1 : 0;
    for (let i = 0; i < count; i++) {
      const x = wx + rnd(cx, cy, 70 + i) * TREE_CELL;
      const y = wy + rnd(cx, cy, 80 + i) * TREE_CELL;
      const r = 5 + rnd(cx, cy, 90 + i) * 4.5;
      if (Math.abs(x - riverX(y)) < 95 + r) continue;
      if (roadDist(x, y) < 13 + r) continue;
      if (hitsSolid(x, y, r + 3)) continue;
      const rr = inRedForest(x, y);
      let tone = hash(cx, cy, 100 + i) % 3;
      if (rr < 1 || (rr < 1.25 && rnd(cx, cy, 110 + i) < 0.5)) tone = 3 + hash(cx, cy, 120 + i) % 3;
      list.push({ x, y, r, tone });
    }
    if (treeCache.size > 6000) treeCache.clear();
    treeCache.set(key, list);
    return list;
  }

  const treeBase = ['#34472f', '#3e5233', '#4b5a34', '#7d3f26', '#8e4a26', '#6d3a2a'];
  const treeTop = ['#45603b', '#52693f', '#647243', '#a45a30', '#b66a2c', '#8d4c34'];
  const roofs = ['#8d8b80', '#7c7a70', '#9a927c'];
  const roofsLight = ['#a3a196', '#908e84', '#b0a78e'];
  const houseRoof = ['#7e5a44', '#6b6558', '#5f6d5a'];
  const houseRoofLight = ['#946b50', '#7e786a', '#71806b'];
  const fieldTone = ['#6b6a40', '#5d6a44', '#75683e'];
  const fieldLine = ['#5c5b36', '#4f5c3a', '#655932'];

  let groundPattern = null;
  let groundTile = 0;

  function makeGround(ctx) {
    const n = 256;
    const c = document.createElement('canvas');
    c.width = n;
    c.height = n;
    const g = c.getContext('2d');
    g.fillStyle = '#565d46';
    g.fillRect(0, 0, n, n);
    for (let i = 0; i < 900; i++) {
      const x = rnd(i, 1, 201) * n;
      const y = rnd(i, 2, 201) * n;
      const k = hash(i, 3, 201) % 4;
      g.fillStyle = k === 0 ? 'rgba(40,48,30,0.35)' : k === 1 ? 'rgba(110,116,80,0.30)' : k === 2 ? 'rgba(70,60,40,0.28)' : 'rgba(130,128,96,0.22)';
      const s = 1 + rnd(i, 4, 201) * 2.4;
      g.fillRect(x, y, s, s * (0.6 + rnd(i, 5, 201)));
    }
    g.strokeStyle = 'rgba(38,46,28,0.45)';
    g.lineWidth = 1;
    g.beginPath();
    for (let i = 0; i < 70; i++) {
      const x = rnd(i, 6, 201) * n;
      const y = rnd(i, 7, 201) * n;
      g.moveTo(x, y);
      g.lineTo(x + 1.5, y - 4);
      g.moveTo(x + 2, y);
      g.lineTo(x + 3.5, y - 3);
    }
    g.stroke();
    groundPattern = ctx.createPattern(c, 'repeat');
    groundTile = n;
  }

  function drawGround(ctx, camX, camY, scale, dpr, w, h) {
    if (!groundPattern) makeGround(ctx);
    const ox = -((camX * scale) % groundTile) + (w / 2) % groundTile;
    const oy = -((camY * scale) % groundTile) + (h / 2) % groundTile;
    ctx.setTransform(dpr, 0, 0, dpr, ox * dpr, oy * dpr);
    ctx.fillStyle = groundPattern;
    ctx.fillRect(-ox - groundTile, -oy - groundTile, w + groundTile * 2, h + groundTile * 2);
  }

  function pathPoly(ctx, pts) {
    ctx.moveTo(pts[0][0], pts[0][1]);
    for (let i = 1; i < pts.length; i++) ctx.lineTo(pts[i][0], pts[i][1]);
  }

  function drawRiver(ctx, y0, y1) {
    const a = Math.floor((y0 - 200) / 60) * 60;
    const b = y1 + 200;
    ctx.lineJoin = 'round';
    ctx.lineCap = 'butt';
    ctx.beginPath();
    for (let y = a; y <= b; y += 60) {
      const x = riverX(y);
      if (y === a) ctx.moveTo(x, y);
      else ctx.lineTo(x, y);
    }
    ctx.strokeStyle = '#7a7557';
    ctx.lineWidth = 190;
    ctx.stroke();
    ctx.strokeStyle = '#3f5a62';
    ctx.lineWidth = 160;
    ctx.stroke();
    ctx.strokeStyle = '#4a6a72';
    ctx.lineWidth = 96;
    ctx.stroke();
  }

  function drawRipples(ctx, x0, y0, x1, y1, t) {
    ctx.strokeStyle = 'rgba(190,215,215,0.22)';
    ctx.lineWidth = 0.8;
    ctx.beginPath();
    const a = Math.floor(y0 / 40) - 1;
    const b = Math.floor(y1 / 40) + 1;
    for (let i = a; i <= b; i++) {
      for (let k = 0; k < 3; k++) {
        const y = i * 40 + rnd(i, k, 301) * 40;
        const x = riverX(y) + (rnd(i, k, 302) - 0.5) * 120;
        if (x < x0 - 20 || x > x1 + 20) continue;
        const ph = (t / 2600 + rnd(i, k, 303)) % 1;
        const len = 6 + rnd(i, k, 304) * 10;
        const yy = y + ph * 26;
        ctx.moveTo(x - len, yy);
        ctx.quadraticCurveTo(x, yy - 1.6, x + len, yy);
      }
    }
    ctx.stroke();
  }

  function drawRoads(ctx, x0, y0, x1, y1) {
    ctx.lineJoin = 'round';
    ctx.lineCap = 'butt';
    const pad = 40;
    const vis = [];
    for (const r of roads) {
      let ax = 1e9;
      let ay = 1e9;
      let bx = -1e9;
      let by = -1e9;
      for (const p of r.pts) {
        if (p[0] < ax) ax = p[0];
        if (p[0] > bx) bx = p[0];
        if (p[1] < ay) ay = p[1];
        if (p[1] > by) by = p[1];
      }
      if (bx < x0 - pad || ax > x1 + pad || by < y0 - pad || ay > y1 + pad) continue;
      vis.push(r);
    }
    for (const r of vis) {
      ctx.beginPath();
      pathPoly(ctx, r.pts);
      ctx.strokeStyle = '#4a4b3c';
      ctx.lineWidth = r.w + 5;
      ctx.stroke();
      ctx.strokeStyle = r.w > 10 ? '#3e3f3d' : '#6b6248';
      ctx.lineWidth = r.w;
      ctx.stroke();
      if (r.w > 10) {
        ctx.strokeStyle = 'rgba(214,206,170,0.5)';
        ctx.lineWidth = 0.9;
        ctx.setLineDash([9, 11]);
        ctx.stroke();
        ctx.setLineDash([]);
      }
    }
    ctx.beginPath();
    pathPoly(ctx, rail);
    ctx.strokeStyle = '#5a5444';
    ctx.lineWidth = 11;
    ctx.stroke();
    ctx.strokeStyle = '#3a3128';
    ctx.lineWidth = 8;
    ctx.setLineDash([1.6, 3.4]);
    ctx.stroke();
    ctx.setLineDash([]);
    ctx.strokeStyle = '#9a9488';
    ctx.lineWidth = 5.2;
    ctx.stroke();
    ctx.strokeStyle = '#4b453a';
    ctx.lineWidth = 3.8;
    ctx.stroke();
    ctx.strokeStyle = '#3a3128';
    ctx.lineWidth = 3.8;
    ctx.setLineDash([1.6, 3.4]);
    ctx.stroke();
    ctx.setLineDash([]);
  }

  function drawBridges(ctx, x0, y0, x1, y1) {
    for (const r of roads) {
      for (let i = 0; i + 1 < r.pts.length; i++) {
        const a = r.pts[i];
        const b = r.pts[i + 1];
        for (let s = 0; s <= 40; s++) {
          const x = a[0] + (b[0] - a[0]) * s / 40;
          const y = a[1] + (b[1] - a[1]) * s / 40;
          const xn = a[0] + (b[0] - a[0]) * (s + 1) / 40;
          const yn = a[1] + (b[1] - a[1]) * (s + 1) / 40;
          if ((x - riverX(y)) * (xn - riverX(yn)) > 0) continue;
          const cx = (x + xn) / 2;
          const cy = (y + yn) / 2;
          if (cx < x0 - 150 || cx > x1 + 150 || cy < y0 - 150 || cy > y1 + 150) continue;
          const l = Math.hypot(b[0] - a[0], b[1] - a[1]);
          const ux = (b[0] - a[0]) / l;
          const uy = (b[1] - a[1]) / l;
          ctx.lineCap = 'butt';
          ctx.beginPath();
          ctx.moveTo(cx - ux * 105, cy - uy * 105);
          ctx.lineTo(cx + ux * 105, cy + uy * 105);
          ctx.strokeStyle = 'rgba(0,0,0,0.3)';
          ctx.lineWidth = r.w + 16;
          ctx.stroke();
          ctx.strokeStyle = '#8b887c';
          ctx.lineWidth = r.w + 8;
          ctx.stroke();
          ctx.strokeStyle = '#444543';
          ctx.lineWidth = r.w;
          ctx.stroke();
        }
      }
    }
  }

  function drawGrid(ctx, x0, y0, x1, y1, px) {
    ctx.strokeStyle = 'rgba(226,220,190,0.20)';
    ctx.lineWidth = px;
    ctx.beginPath();
    const ax = Math.max(0, Math.floor(x0 / 100) * 100);
    const ay = Math.max(0, Math.floor(y0 / 100) * 100);
    for (let y = ay; y <= Math.min(SIZE, y1); y += 100) {
      for (let x = ax; x <= Math.min(SIZE, x1); x += 100) {
        ctx.moveTo(x - 2.5, y);
        ctx.lineTo(x + 2.5, y);
        ctx.moveTo(x, y - 2.5);
        ctx.lineTo(x, y + 2.5);
      }
    }
    ctx.stroke();
    ctx.strokeStyle = 'rgba(226,220,190,0.16)';
    ctx.setLineDash([6, 8]);
    ctx.beginPath();
    for (let x = Math.ceil(x0 / 1000) * 1000; x <= x1; x += 1000) {
      if (x < 0 || x > SIZE) continue;
      ctx.moveTo(x, Math.max(0, y0));
      ctx.lineTo(x, Math.min(SIZE, y1));
    }
    for (let y = Math.ceil(y0 / 1000) * 1000; y <= y1; y += 1000) {
      if (y < 0 || y > SIZE) continue;
      ctx.moveTo(Math.max(0, x0), y);
      ctx.lineTo(Math.min(SIZE, x1), y);
    }
    ctx.stroke();
    ctx.setLineDash([]);
    ctx.fillStyle = 'rgba(232,224,196,0.34)';
    ctx.font = '700 7px monospace';
    ctx.textAlign = 'left';
    ctx.textBaseline = 'top';
    const sx0 = Math.max(0, Math.floor(x0 / 1000));
    const sy0 = Math.max(0, Math.floor(y0 / 1000));
    for (let sy = sy0; sy <= Math.min(9, Math.floor(y1 / 1000)); sy++) {
      for (let sx = sx0; sx <= Math.min(9, Math.floor(x1 / 1000)); sx++) {
        ctx.fillText(sectorName(sx * 1000 + 1, sy * 1000 + 1), sx * 1000 + 5, sy * 1000 + 5);
      }
    }
    if (x0 < 0 || y0 < 0 || x1 > SIZE || y1 > SIZE) {
      ctx.fillStyle = 'rgba(10,12,8,0.6)';
      if (x0 < 0) ctx.fillRect(x0, y0, -x0, y1 - y0);
      if (x1 > SIZE) ctx.fillRect(SIZE, y0, x1 - SIZE, y1 - y0);
      if (y0 < 0) ctx.fillRect(Math.max(0, x0), y0, Math.min(SIZE, x1) - Math.max(0, x0), -y0);
      if (y1 > SIZE) ctx.fillRect(Math.max(0, x0), SIZE, Math.min(SIZE, x1) - Math.max(0, x0), y1 - SIZE);
      ctx.strokeStyle = '#d8402c';
      ctx.lineWidth = 2;
      ctx.setLineDash([10, 6]);
      ctx.strokeRect(0, 0, SIZE, SIZE);
      ctx.setLineDash([]);
    }
  }

  function drawSites(ctx, x0, y0, x1, y1, px) {
    ctx.textAlign = 'left';
    ctx.textBaseline = 'bottom';
    ctx.font = '700 7px monospace';
    for (const s of sites) {
      const h = s.half;
      if (s.x + h < x0 - 30 || s.x - h > x1 + 30 || s.y + h < y0 - 30 || s.y - h > y1 + 30) continue;
      ctx.fillStyle = 'rgba(166,255,92,0.06)';
      ctx.fillRect(s.x - h, s.y - h, h * 2, h * 2);
      ctx.strokeStyle = 'rgba(232,224,196,0.55)';
      ctx.lineWidth = Math.max(px, 1.2);
      ctx.setLineDash([5, 4]);
      ctx.strokeRect(s.x - h, s.y - h, h * 2, h * 2);
      ctx.setLineDash([]);
      for (let k = 0; k < 4; k++) {
        const cx = s.x + (k & 1 ? h : -h);
        const cy = s.y + (k & 2 ? h : -h);
        ctx.fillStyle = '#d8d2bc';
        ctx.fillRect(cx - 2, cy - 2, 4, 4);
        ctx.fillStyle = '#b5442e';
        ctx.fillRect(cx - 2, cy - 2, 4, 2);
      }
      ctx.fillStyle = 'rgba(232,224,196,0.7)';
      ctx.fillText('PLOT ' + String(s.no).padStart(2, '0') + ' ' + s.name.toUpperCase(), s.x - h, s.y - h - 3);
    }
  }

  function drawBuilding(ctx, it) {
    ctx.fillStyle = 'rgba(0,0,0,0.32)';
    ctx.beginPath();
    ctx.moveTo(it.x, it.y + it.h);
    ctx.lineTo(it.x + 7, it.y + it.h + 10);
    ctx.lineTo(it.x + it.w + 7, it.y + it.h + 10);
    ctx.lineTo(it.x + it.w + 7, it.y + 10);
    ctx.lineTo(it.x + it.w, it.y);
    ctx.closePath();
    ctx.fill();
    ctx.fillStyle = roofs[it.tone];
    ctx.fillRect(it.x, it.y, it.w, it.h);
    ctx.fillStyle = roofsLight[it.tone];
    ctx.fillRect(it.x + 2, it.y + 2, it.w - 4, it.h - 4);
    ctx.fillStyle = roofs[it.tone];
    ctx.fillRect(it.x + 3.2, it.y + 3.2, it.w - 6.4, it.h - 6.4);
    const long = it.w > it.h;
    const n = Math.floor((long ? it.w : it.h) / 22);
    ctx.fillStyle = 'rgba(40,40,36,0.55)';
    for (let i = 0; i < n; i++) {
      const f = (i + 0.5) / n;
      const vx = long ? it.x + it.w * f : it.x + it.w / 2;
      const vy = long ? it.y + it.h / 2 : it.y + it.h * f;
      if ((hash(it.seed, i, 401) & 3) === 0) continue;
      ctx.fillRect(vx - 2, vy - 2, 4, 4);
    }
    const moss = hash(it.seed, 7, 402);
    if ((moss & 3) !== 0) {
      ctx.fillStyle = 'rgba(70,96,52,0.55)';
      ctx.beginPath();
      for (let i = 0; i < 3; i++) {
        const mx = it.x + 5 + rnd(it.seed, i, 403) * (it.w - 10);
        const my = it.y + 5 + rnd(it.seed, i, 404) * (it.h - 10);
        ctx.moveTo(mx + 4, my);
        ctx.arc(mx, my, 2.5 + rnd(it.seed, i, 405) * 3, 0, TAU);
      }
      ctx.fill();
    }
  }

  function drawHouse(ctx, it) {
    ctx.save();
    ctx.translate(it.x, it.y);
    ctx.rotate(it.rot);
    ctx.fillStyle = 'rgba(0,0,0,0.3)';
    ctx.fillRect(-7, -4, 20, 14);
    ctx.fillStyle = houseRoof[it.tone];
    ctx.fillRect(-9, -6.5, 18, 6.5);
    ctx.fillStyle = houseRoofLight[it.tone];
    ctx.fillRect(-9, 0, 18, 6.5);
    ctx.fillStyle = '#3a3630';
    ctx.fillRect(3.5, -4.2, 2.4, 2.4);
    ctx.restore();
  }

  function drawPlot(ctx, it) {
    ctx.save();
    ctx.translate(it.x, it.y);
    ctx.rotate(it.rot);
    ctx.fillStyle = '#5c5a3c';
    ctx.fillRect(-13, -10, 26, 20);
    ctx.strokeStyle = '#6f7a4a';
    ctx.lineWidth = 1.2;
    ctx.beginPath();
    for (let i = -8; i <= 8; i += 4) {
      ctx.moveTo(-11, i);
      ctx.lineTo(11, i);
    }
    ctx.stroke();
    ctx.strokeStyle = 'rgba(60,50,36,0.8)';
    ctx.lineWidth = 0.7;
    ctx.strokeRect(-14, -11, 28, 22);
    ctx.restore();
  }

  function drawField(ctx, it) {
    const w = it.x1 - it.x0;
    const h = it.y1 - it.y0;
    ctx.fillStyle = fieldTone[it.tone];
    ctx.fillRect(it.x0, it.y0, w, h);
    ctx.strokeStyle = fieldLine[it.tone];
    ctx.lineWidth = 2.2;
    ctx.beginPath();
    if (it.vertical) {
      for (let x = it.x0 + 5; x < it.x1; x += 9) {
        ctx.moveTo(x, it.y0 + 2);
        ctx.lineTo(x, it.y1 - 2);
      }
    } else {
      for (let y = it.y0 + 5; y < it.y1; y += 9) {
        ctx.moveTo(it.x0 + 2, y);
        ctx.lineTo(it.x1 - 2, y);
      }
    }
    ctx.stroke();
  }

  function drawSwamp(ctx, it) {
    ctx.fillStyle = '#4c5a40';
    ctx.beginPath();
    ctx.ellipse(it.x, it.y, it.rx, it.ry, it.rot, 0, TAU);
    ctx.fill();
    ctx.fillStyle = '#3c5350';
    ctx.beginPath();
    ctx.ellipse(it.x, it.y, it.rx * 0.82, it.ry * 0.8, it.rot, 0, TAU);
    ctx.fill();
    ctx.fillStyle = 'rgba(120,150,96,0.5)';
    ctx.beginPath();
    for (let i = 0; i < 7; i++) {
      const a = rnd(it.x | 0, i, 501) * TAU;
      const d = rnd(it.y | 0, i, 502) * 0.6;
      const lx = it.x + Math.cos(a + it.rot) * it.rx * d;
      const ly = it.y + Math.sin(a + it.rot) * it.ry * d;
      ctx.moveTo(lx + 3, ly);
      ctx.arc(lx, ly, 2 + rnd(i, 3, 503) * 2.5, 0, TAU);
    }
    ctx.fill();
  }

  function drawCooling(ctx, it) {
    const w = it.x1 - it.x0;
    const h = it.y1 - it.y0;
    ctx.fillStyle = '#7d7a66';
    ctx.beginPath();
    ctx.roundRect(it.x0, it.y0, w, h, 60);
    ctx.fill();
    ctx.fillStyle = '#3c5660';
    ctx.beginPath();
    ctx.roundRect(it.x0 + 12, it.y0 + 12, w - 24, h - 24, 50);
    ctx.fill();
    ctx.fillStyle = '#466872';
    ctx.beginPath();
    ctx.roundRect(it.x0 + 60, it.y0 + 60, w - 120, h - 120, 40);
    ctx.fill();
    ctx.strokeStyle = '#7d7a66';
    ctx.lineWidth = 6;
    ctx.beginPath();
    ctx.moveTo(it.x0 + w / 2, it.y0 + 10);
    ctx.lineTo(it.x0 + w / 2, it.y1 - 200);
    ctx.stroke();
  }

  function drawStadium(ctx, it) {
    const cx = (it.x0 + it.x1) / 2;
    const cy = (it.y0 + it.y1) / 2;
    ctx.fillStyle = '#7b786c';
    ctx.beginPath();
    ctx.ellipse(cx, cy, 76, 56, 0, 0, TAU);
    ctx.fill();
    ctx.fillStyle = '#7d4f3a';
    ctx.beginPath();
    ctx.ellipse(cx, cy, 62, 43, 0, 0, TAU);
    ctx.fill();
    ctx.fillStyle = '#566b42';
    ctx.beginPath();
    ctx.ellipse(cx, cy, 50, 32, 0, 0, TAU);
    ctx.fill();
    ctx.strokeStyle = 'rgba(230,226,200,0.4)';
    ctx.lineWidth = 0.8;
    ctx.strokeRect(cx - 34, cy - 20, 68, 40);
    ctx.beginPath();
    ctx.moveTo(cx, cy - 20);
    ctx.lineTo(cx, cy + 20);
    ctx.moveTo(cx + 7, cy);
    ctx.arc(cx, cy, 7, 0, TAU);
    ctx.stroke();
  }

  function drawWheel(ctx, it, t) {
    const x = it.x;
    const y = it.y;
    ctx.save();
    ctx.translate(x + 26, y + 30);
    ctx.transform(1, 0, -0.5, 0.55, 0, 0);
    ctx.strokeStyle = 'rgba(0,0,0,0.3)';
    ctx.lineWidth = 3;
    ctx.beginPath();
    ctx.arc(0, 0, 44, 0, TAU);
    for (let i = 0; i < 10; i++) {
      const a = i / 10 * TAU;
      ctx.moveTo(0, 0);
      ctx.lineTo(Math.cos(a) * 44, Math.sin(a) * 44);
    }
    ctx.stroke();
    ctx.restore();
    ctx.fillStyle = '#6f6c60';
    ctx.fillRect(x - 30, y - 5, 60, 10);
    ctx.strokeStyle = '#c9a23a';
    ctx.lineWidth = 2.2;
    ctx.beginPath();
    ctx.moveTo(x - 46, y);
    ctx.lineTo(x + 46, y);
    ctx.stroke();
    const sway = Math.sin(t / 2300) * 0.8;
    for (let i = 0; i < 9; i++) {
      const px = x - 44 + i * 11;
      ctx.fillStyle = i % 2 ? '#d8b044' : '#c6532f';
      ctx.fillRect(px - 2.6 + sway, y - 3.4, 5.2, 6.8);
    }
    ctx.fillStyle = '#4a483f';
    ctx.fillRect(x - 3, y - 9, 6, 18);
  }

  function drawReactor(ctx, t) {
    const x = reactor.x0;
    const y = reactor.y0;
    ctx.strokeStyle = 'rgba(30,30,26,0.7)';
    ctx.lineWidth = 1.2;
    ctx.setLineDash([5, 4]);
    ctx.strokeRect(x + 6, y + 6, reactor.x1 - x - 12, reactor.y1 - y - 12);
    ctx.setLineDash([]);
    ctx.fillStyle = '#5a5950';
    ctx.fillRect(x + 20, y + 20, reactor.x1 - x - 40, reactor.y1 - y - 40);

    ctx.fillStyle = 'rgba(0,0,0,0.36)';
    ctx.beginPath();
    ctx.moveTo(x + 70, y + 250);
    ctx.lineTo(x + 86, y + 274);
    ctx.lineTo(x + 566, y + 274);
    ctx.lineTo(x + 566, y + 124);
    ctx.lineTo(x + 550, y + 100);
    ctx.closePath();
    ctx.fill();

    ctx.fillStyle = '#8f8d82';
    ctx.fillRect(x + 70, y + 180, 480, 70);
    ctx.fillStyle = '#a19f94';
    ctx.fillRect(x + 74, y + 184, 472, 62);
    ctx.strokeStyle = 'rgba(60,60,54,0.6)';
    ctx.lineWidth = 1;
    ctx.beginPath();
    for (let i = 1; i < 16; i++) {
      ctx.moveTo(x + 70 + i * 30, y + 184);
      ctx.lineTo(x + 70 + i * 30, y + 246);
    }
    ctx.stroke();

    for (let i = 0; i < 4; i++) {
      const bx = x + 80 + i * 120;
      const by = y + 86;
      ctx.fillStyle = '#7f7d73';
      ctx.fillRect(bx, by, 96, 94);
      ctx.fillStyle = i === 3 ? '#4a4a44' : '#96948a';
      ctx.fillRect(bx + 6, by + 6, 84, 82);
      if (i < 3) {
        ctx.fillStyle = '#6e6c63';
        ctx.fillRect(bx + 30, by + 28, 36, 36);
      }
    }

    const hx = x + 80 + 3 * 120 + 48;
    const hy = y + 86 + 46;
    ctx.fillStyle = '#23231f';
    ctx.beginPath();
    for (let i = 0; i < 14; i++) {
      const a = i / 14 * TAU;
      const r = 24 + rnd(i, 1, 601) * 16;
      const px = hx + Math.cos(a) * r;
      const py = hy + Math.sin(a) * r;
      if (i === 0) ctx.moveTo(px, py);
      else ctx.lineTo(px, py);
    }
    ctx.closePath();
    ctx.fill();
    const glow = 0.35 + 0.2 * Math.sin(t / 700);
    ctx.fillStyle = 'rgba(190,255,120,' + glow.toFixed(3) + ')';
    ctx.beginPath();
    ctx.arc(hx, hy, 9, 0, TAU);
    ctx.fill();
    ctx.fillStyle = 'rgba(190,255,120,' + (glow * 0.35).toFixed(3) + ')';
    ctx.beginPath();
    ctx.arc(hx, hy, 20, 0, TAU);
    ctx.fill();
    ctx.strokeStyle = '#3a3a34';
    ctx.lineWidth = 2;
    ctx.beginPath();
    for (let i = 0; i < 9; i++) {
      const a = rnd(i, 2, 601) * TAU;
      const r0 = 26 + rnd(i, 3, 601) * 10;
      const r1 = r0 + 10 + rnd(i, 4, 601) * 26;
      ctx.moveTo(hx + Math.cos(a) * r0, hy + Math.sin(a) * r0);
      ctx.lineTo(hx + Math.cos(a + 0.2) * r1, hy + Math.sin(a + 0.2) * r1);
    }
    ctx.stroke();

    const cx = x + 380;
    const cy = y + 62;
    ctx.strokeStyle = 'rgba(0,0,0,0.34)';
    ctx.lineWidth = 9;
    ctx.lineCap = 'butt';
    ctx.beginPath();
    ctx.moveTo(cx, cy);
    ctx.lineTo(cx + 90, cy + 130);
    ctx.stroke();
    const rings = ['#c8c2b0', '#b5442e', '#c8c2b0', '#b5442e', '#2a2a26'];
    for (let i = 0; i < rings.length; i++) {
      ctx.fillStyle = rings[i];
      ctx.beginPath();
      ctx.arc(cx, cy, 15 - i * 2.8, 0, TAU);
      ctx.fill();
    }

    for (let i = 0; i < 2; i++) {
      const tx = x + 150 + i * 150;
      const ty = y + 380;
      ctx.fillStyle = 'rgba(0,0,0,0.32)';
      ctx.beginPath();
      ctx.ellipse(tx + 22, ty + 30, 62, 58, 0.6, 0, TAU);
      ctx.fill();
      ctx.fillStyle = '#9b988c';
      ctx.beginPath();
      ctx.arc(tx, ty, 58, 0, TAU);
      ctx.fill();
      ctx.fillStyle = '#87857a';
      ctx.beginPath();
      ctx.arc(tx, ty, 46, 0, TAU);
      ctx.fill();
      ctx.fillStyle = '#2f302c';
      ctx.beginPath();
      ctx.arc(tx, ty, 34, 0, TAU);
      ctx.fill();
    }

    ctx.fillStyle = '#84827a';
    ctx.fillRect(x + 420, y + 320, 120, 46);
    ctx.fillRect(x + 440, y + 400, 60, 160);
    ctx.fillStyle = '#98968c';
    ctx.fillRect(x + 424, y + 324, 112, 38);
    ctx.fillRect(x + 444, y + 404, 52, 152);
    ctx.fillStyle = '#6c6a62';
    ctx.fillRect(x + 60, y + 300, 40, 22);
    ctx.fillRect(x + 60, y + 520, 180, 30);
    ctx.fillStyle = '#7c7a70';
    ctx.fillRect(x + 63, y + 523, 174, 24);
  }

  function drawPylon(ctx, it) {
    ctx.strokeStyle = 'rgba(0,0,0,0.3)';
    ctx.lineWidth = 1.6;
    ctx.beginPath();
    ctx.moveTo(it.x, it.y);
    ctx.lineTo(it.x + 16, it.y + 22);
    ctx.stroke();
    ctx.strokeStyle = '#b9b4a2';
    ctx.lineWidth = 1;
    ctx.beginPath();
    ctx.rect(it.x - 4, it.y - 4, 8, 8);
    ctx.moveTo(it.x - 4, it.y - 4);
    ctx.lineTo(it.x + 4, it.y + 4);
    ctx.moveTo(it.x + 4, it.y - 4);
    ctx.lineTo(it.x - 4, it.y + 4);
    ctx.moveTo(it.x - 10, it.y + 7);
    ctx.lineTo(it.x + 10, it.y - 7);
    ctx.stroke();
  }

  function drawWires(ctx) {
    ctx.strokeStyle = 'rgba(20,20,18,0.5)';
    ctx.lineWidth = 0.6;
    ctx.beginPath();
    for (const o of [-8, 0, 8]) {
      ctx.moveTo(pylons[0][0] + o, pylons[0][1] + o * 0.7 * -1);
      for (let i = 1; i < pylons.length; i++) ctx.lineTo(pylons[i][0] + o, pylons[i][1] - o * 0.7);
    }
    ctx.stroke();
  }

  function drawDebris(ctx, it) {
    ctx.save();
    ctx.translate(it.x, it.y);
    if (it.type === 0) {
      ctx.fillStyle = 'rgba(0,0,0,0.3)';
      ctx.fillRect(-4, -2, 12, 9);
      const c = ['#7a5a3a', '#55604a', '#8a7a4a'];
      for (let i = 0; i < 3; i++) {
        ctx.fillStyle = c[i];
        ctx.beginPath();
        ctx.arc(-3 + i * 3.4, (i % 2) * 2.6 - 1, 2.1, 0, TAU);
        ctx.fill();
      }
    } else if (it.type === 1 || it.type === 5) {
      ctx.rotate(it.rot);
      ctx.fillStyle = 'rgba(0,0,0,0.3)';
      ctx.fillRect(-8, -3, 20, 10);
      ctx.fillStyle = it.type === 1 ? '#5c6a4c' : '#7a5c3c';
      ctx.fillRect(-10, -4.5, 13, 9);
      ctx.fillStyle = it.type === 1 ? '#49543c' : '#5d4630';
      ctx.fillRect(3.6, -4, 6, 8);
      ctx.fillStyle = '#22241e';
      ctx.fillRect(7.4, -3, 1.6, 6);
    } else if (it.type === 2) {
      ctx.fillStyle = 'rgba(0,0,0,0.3)';
      ctx.beginPath();
      ctx.ellipse(2.5, 3, 8, 6, 0, 0, TAU);
      ctx.fill();
      ctx.fillStyle = '#a8924e';
      ctx.beginPath();
      ctx.arc(0, 0, 6.5, 0, TAU);
      ctx.fill();
      ctx.fillStyle = '#c0aa62';
      ctx.beginPath();
      ctx.arc(-1.2, -1.2, 3.6, 0, TAU);
      ctx.fill();
    } else if (it.type === 3) {
      ctx.fillStyle = '#6c6a60';
      ctx.beginPath();
      ctx.arc(0, 0, 4.4, 0, TAU);
      ctx.fill();
      ctx.fillStyle = '#20282a';
      ctx.beginPath();
      ctx.arc(0, 0, 2.8, 0, TAU);
      ctx.fill();
      ctx.fillStyle = '#5a4634';
      ctx.fillRect(-5.5, -0.7, 11, 1.4);
    } else if (it.type === 4) {
      ctx.strokeStyle = '#6a6252';
      ctx.lineWidth = 1.1;
      ctx.beginPath();
      for (let i = 0; i < 5; i++) {
        ctx.moveTo(-9 + i * 4.5, -3);
        ctx.lineTo(-9 + i * 4.5, 3);
      }
      ctx.moveTo(-10, 0);
      ctx.lineTo(10, 0.8);
      ctx.stroke();
    } else {
      ctx.fillStyle = 'rgba(0,0,0,0.3)';
      ctx.fillRect(0.5, 0.5, 1.3, 7);
      ctx.fillStyle = '#e4c93a';
      ctx.beginPath();
      ctx.moveTo(0, -5.5);
      ctx.lineTo(5, 3.2);
      ctx.lineTo(-5, 3.2);
      ctx.closePath();
      ctx.fill();
      ctx.fillStyle = '#26221a';
      ctx.beginPath();
      ctx.arc(0, 0.6, 1.5, 0, TAU);
      ctx.fill();
    }
    ctx.restore();
  }

  function drawTrees(ctx, x0, y0, x1, y1) {
    const cx0 = Math.max(0, Math.floor((x0 - 12) / TREE_CELL));
    const cy0 = Math.max(0, Math.floor((y0 - 12) / TREE_CELL));
    const cx1 = Math.min(199, Math.floor((x1 + 12) / TREE_CELL));
    const cy1 = Math.min(199, Math.floor((y1 + 12) / TREE_CELL));
    const all = [];
    for (let cy = cy0; cy <= cy1; cy++) {
      for (let cx = cx0; cx <= cx1; cx++) {
        const l = treesFor(cx, cy);
        for (let i = 0; i < l.length; i++) all.push(l[i]);
      }
    }
    if (!all.length) return;
    ctx.fillStyle = 'rgba(0,0,0,0.26)';
    ctx.beginPath();
    for (const t of all) {
      ctx.moveTo(t.x + 2.5 + t.r, t.y + 3.5);
      ctx.arc(t.x + 2.5, t.y + 3.5, t.r, 0, TAU);
    }
    ctx.fill();
    for (let k = 0; k < 6; k++) {
      let any = false;
      ctx.beginPath();
      for (const t of all) {
        if (t.tone !== k) continue;
        any = true;
        ctx.moveTo(t.x + t.r, t.y);
        ctx.arc(t.x, t.y, t.r, 0, TAU);
      }
      if (!any) continue;
      ctx.fillStyle = treeBase[k];
      ctx.fill();
      ctx.beginPath();
      for (const t of all) {
        if (t.tone !== k) continue;
        const r = t.r * 0.58;
        ctx.moveTo(t.x - t.r * 0.22 + r, t.y - t.r * 0.26);
        ctx.arc(t.x - t.r * 0.22, t.y - t.r * 0.26, r, 0, TAU);
      }
      ctx.fillStyle = treeTop[k];
      ctx.fill();
    }
  }

  function drawItem(ctx, it, t) {
    switch (it.kind) {
      case 'paving':
        ctx.fillStyle = '#5f5e54';
        ctx.fillRect(it.x0, it.y0, it.x1 - it.x0, it.y1 - it.y0);
        break;
      case 'yard':
        ctx.fillStyle = '#586048';
        ctx.fillRect(it.x0, it.y0, it.x1 - it.x0, it.y1 - it.y0);
        break;
      case 'field': drawField(ctx, it); break;
      case 'plot': drawPlot(ctx, it); break;
      case 'swamp': drawSwamp(ctx, it); break;
      case 'cooling': drawCooling(ctx, it); break;
      case 'stadium': drawStadium(ctx, it); break;
      case 'b': drawBuilding(ctx, it); break;
      case 'house': drawHouse(ctx, it); break;
      case 'reactor': drawReactor(ctx, t); break;
      case 'wheel': drawWheel(ctx, it, t); break;
      case 'debris': drawDebris(ctx, it); break;
      case 'wires': drawWires(ctx); break;
      case 'pylon': drawPylon(ctx, it); break;
    }
  }

  const frameItems = [];

  function draw(ctx, x0, y0, x1, y1, px, t) {
    const dx = (redForest.x - (x0 + x1) / 2);
    const dy = (redForest.y - (y0 + y1) / 2);
    if (Math.abs(dx) < redForest.rx + (x1 - x0) && Math.abs(dy) < redForest.ry + (y1 - y0)) {
      ctx.save();
      ctx.translate(redForest.x, redForest.y);
      ctx.scale(1, redForest.ry / redForest.rx);
      const g = ctx.createRadialGradient(0, 0, redForest.rx * 0.3, 0, 0, redForest.rx * 1.25);
      g.addColorStop(0, 'rgba(122,62,40,0.62)');
      g.addColorStop(0.7, 'rgba(122,62,40,0.42)');
      g.addColorStop(1, 'rgba(122,62,40,0)');
      ctx.fillStyle = g;
      ctx.beginPath();
      ctx.arc(0, 0, redForest.rx * 1.25, 0, TAU);
      ctx.fill();
      ctx.restore();
    }

    stamp++;
    frameItems.length = 0;
    const bx0 = Math.max(0, Math.floor((x0 - 30) / BUCKET));
    const by0 = Math.max(0, Math.floor((y0 - 30) / BUCKET));
    const bx1 = Math.min(BN - 1, Math.floor((x1 + 30) / BUCKET));
    const by1 = Math.min(BN - 1, Math.floor((y1 + 30) / BUCKET));
    for (let by = by0; by <= by1; by++) {
      for (let bx = bx0; bx <= bx1; bx++) {
        const list = buckets[by * BN + bx];
        for (let i = 0; i < list.length; i++) {
          const it = list[i];
          if (it.stamp === stamp) continue;
          it.stamp = stamp;
          if (it.x1 < x0 - 30 || it.x0 > x1 + 30 || it.y1 < y0 - 30 || it.y0 > y1 + 30) continue;
          frameItems.push(it);
        }
      }
    }
    frameItems.sort((a, b) => a.z - b.z);
    let i = 0;
    for (; i < frameItems.length && frameItems[i].z < 1; i++) drawItem(ctx, frameItems[i], t);
    const rx = riverX((y0 + y1) / 2);
    const riverNear = rx > x0 - 900 && rx < x1 + 900;
    if (riverNear) {
      drawRiver(ctx, y0, y1);
      drawRipples(ctx, x0, y0, x1, y1, t);
    }
    for (; i < frameItems.length && frameItems[i].z < 2; i++) drawItem(ctx, frameItems[i], t);
    drawRoads(ctx, x0, y0, x1, y1);
    if (riverNear) drawBridges(ctx, x0, y0, x1, y1);
    drawGrid(ctx, x0, y0, x1, y1, px);
    drawSites(ctx, x0, y0, x1, y1, px);
    for (; i < frameItems.length && frameItems[i].z < 4; i++) drawItem(ctx, frameItems[i], t);
    drawTrees(ctx, x0, y0, x1, y1);
    for (; i < frameItems.length; i++) drawItem(ctx, frameItems[i], t);
  }

  function sectorName(x, y) {
    const sx = Math.max(0, Math.min(9, Math.floor(x / 1000)));
    const sy = Math.max(0, Math.min(9, Math.floor(y / 1000)));
    return 'ABCDEFGHIJ'[sx] + '-' + (sy + 1);
  }

  function landmarkNear(x, y) {
    for (const s of sites) {
      if (Math.abs(s.x - x) <= s.half + 25 && Math.abs(s.y - y) <= s.half + 25) return 'the ' + s.name + ' plot';
    }
    let best = null;
    let bd = 1e9;
    for (const l of landmarks) {
      const d = Math.hypot(l.x - x, l.y - y);
      if (d < l.r && d < bd) {
        bd = d;
        best = l;
      }
    }
    if (!best && Math.abs(x - riverX(y)) < 260) return 'the Stryzha river';
    return best ? best.name : null;
  }

  function minimap(n) {
    const c = document.createElement('canvas');
    c.width = n;
    c.height = n;
    const g = c.getContext('2d');
    const k = n / SIZE;
    g.fillStyle = '#4c533e';
    g.fillRect(0, 0, n, n);
    g.fillStyle = '#7d4630';
    g.beginPath();
    g.ellipse(redForest.x * k, redForest.y * k, redForest.rx * k, redForest.ry * k, 0, 0, TAU);
    g.fill();
    g.fillStyle = '#5d6a44';
    for (const list of buckets) {
      for (const it of list) {
        if (it.kind === 'field') g.fillRect(it.x0 * k, it.y0 * k, (it.x1 - it.x0) * k, (it.y1 - it.y0) * k);
      }
    }
    g.strokeStyle = '#48707c';
    g.lineWidth = Math.max(1.5, 170 * k);
    g.beginPath();
    for (let y = 0; y <= SIZE; y += 100) {
      if (y === 0) g.moveTo(riverX(y) * k, 0);
      else g.lineTo(riverX(y) * k, y * k);
    }
    g.stroke();
    g.fillStyle = '#48707c';
    g.fillRect(pond.x0 * k, pond.y0 * k, (pond.x1 - pond.x0) * k, (pond.y1 - pond.y0) * k);
    g.strokeStyle = '#2c2d2a';
    g.lineWidth = 1;
    for (const r of roads) {
      g.beginPath();
      r.pts.forEach((p, i) => (i ? g.lineTo(p[0] * k, p[1] * k) : g.moveTo(p[0] * k, p[1] * k)));
      g.stroke();
    }
    g.setLineDash([2, 2]);
    g.beginPath();
    rail.forEach((p, i) => (i ? g.lineTo(p[0] * k, p[1] * k) : g.moveTo(p[0] * k, p[1] * k)));
    g.stroke();
    g.setLineDash([]);
    g.fillStyle = '#9a988c';
    g.fillRect(town.x0 * k, town.y0 * k, (town.x1 - town.x0) * k, (town.y1 - town.y0) * k);
    g.fillStyle = '#d6d2c2';
    g.fillRect(reactor.x0 * k, reactor.y0 * k, (reactor.x1 - reactor.x0) * k, (reactor.y1 - reactor.y0) * k);
    g.fillStyle = '#b5442e';
    g.fillRect((reactor.x0 + 380) * k - 1, (reactor.y0 + 62) * k - 1, 3, 3);
    g.fillStyle = '#8d7a5c';
    for (const v of villages) g.fillRect(v.x * k - 1.5, v.y * k - 1.5, 3, 3);
    g.strokeStyle = 'rgba(232,224,196,0.75)';
    g.lineWidth = 1;
    for (const s of sites) g.strokeRect(Math.round(s.x * k) - 2.5, Math.round(s.y * k) - 2.5, 5, 5);
    g.strokeStyle = 'rgba(232,224,196,0.14)';
    g.lineWidth = 1;
    g.beginPath();
    for (let i = 1; i < 10; i++) {
      g.moveTo(Math.round(i * n / 10) + 0.5, 0);
      g.lineTo(Math.round(i * n / 10) + 0.5, n);
      g.moveTo(0, Math.round(i * n / 10) + 0.5);
      g.lineTo(n, Math.round(i * n / 10) + 0.5);
    }
    g.stroke();
    return c;
  }

  window.Subota = window.Subota || {};
  window.Subota.world = { draw, drawGround, sectorName, landmarkNear, minimap, riverX, hash, rnd, SIZE };
})();
