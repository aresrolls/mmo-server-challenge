(function () {
  'use strict';

  const D = window.Subota.data;
  const World = window.Subota.world;
  const Sound = window.Subota.audio;
  const R = D.rules;
  const TAU = Math.PI * 2;

  const $ = (id) => document.getElementById(id);
  const canvas = $('view');
  const ctx = canvas.getContext('2d', { alpha: false });
  const enc = new TextEncoder();
  const dec = new TextDecoder();

  const el = {
    hud: $('hud'), join: $('join'), lost: $('lost'), tint: $('tint'),
    idstripe: $('idstripe'), idname: $('idname'), idtitle: $('idtitle'), idbrigade: $('idbrigade'), idgear: $('idgear'),
    clock: $('roundclock'), mutantline: $('mutantline'), radioline: $('radioline'),
    wallet: $('wallet'), lifetime: $('lifetime'), yield: $('yield'), dosefill: $('dosefill'), dosetext: $('dosetext'), dosewarn: $('dosewarn'),
    sickbox: $('sickbox'), cards: $('cards'), chatlog: $('chatlog'), chatin: $('chatin'), toast: $('toast'),
    usebtn: $('usebtn'), usering: $('usering'), stick: $('stick'), knob: $('knob'),
    book: $('book'), canteen: $('canteen'), board: $('board'),
    joinstate: $('joinstate'), nameinput: $('nameinput'), soundbtn: $('soundbtn')
  };

  let ws = null;
  let phase = 'idle';
  let wantName = '';

  const me = {
    id: 0, name: '', x: 5000, y: 5000, sx: 5000, sy: 5000, flags: 0,
    head: Math.PI / 2, moving: false, joined: false
  };
  const prof = { wallet: 0, book: 0, dose: 0, gear: 0, brigade: 0, sick: false, hot: 0, lifetime: 0 };
  const net = { tick: 0, tickAt: 0, lastTick: -1, ext: false, anyFlags: false, frames: 0, drift: 0, sickFall: false };
  const move = { seq: 0, dx: 0, dy: 0, sentAt: 0, acked: 0, lead: 0.06, cx: 0, cy: 0, hasLead: false };
  const input = { keys: new Set(), dest: null, held: false, sx: 0, sy: 0, stick: false, mx: -1, my: -1, useHeld: false };
  const hot = { known: false, x: 0, y: 0, r: R.radius, tick: 0, seed: 0, at: 0 };
  const use = { seq: 0, last: -1e9, pulse: -1e9 };
  const chat = { last: -1e9, mine: '', mineAt: 0, echo: false, line: null };
  const shop = { sentAt: -1e9 };

  const players = new Map();
  const names = new Map();
  const bubbles = new Map();
  const floaters = [];
  const pendingCards = new Map();
  const vis = [];

  const view = { w: 0, h: 0, dpr: 1, scale: 2.6, fog: null, mini: null };
  const perf = { times: new Float32Array(600), draws: new Float32Array(600), n: 0, last: 0 };
  let doseGain = 0;
  let hovered = null;
  let boardTimer = 0;
  let toastTimer = 0;
  let lastHudDose = -1;
  let lastHudYield = -2;
  let lastClock = '';
  let lastSweep = 0;

  function num(v) {
    return Number(v).toLocaleString('en-US');
  }

  function clamp(v, a, b) {
    return v < a ? a : v > b ? b : v;
  }

  function decodeFlags(p, flags) {
    p.flags = flags;
    p.brig = gameLayer() ? flags & 7 : p.id & 7;
    p.gear = (flags >> 3) & 3;
    p.glow = (flags >> 5) & 3;
    p.sick = (flags & 128) !== 0;
  }

  function gameLayer() {
    return net.ext || net.anyFlags;
  }

  function myBrigade() {
    if (net.ext) return prof.brigade;
    return gameLayer() ? me.flags & 7 : me.id & 7;
  }

  function myGear() {
    if (gameLayer() && !net.ext) return (me.flags >> 3) & 3;
    return prof.gear;
  }

  function send(op, n, fill) {
    if (!ws || ws.readyState !== 1) return false;
    const b = new ArrayBuffer(3 + n);
    const v = new DataView(b);
    v.setUint16(0, 1 + n, true);
    v.setUint8(2, op);
    if (fill) fill(v, 3, new Uint8Array(b));
    ws.send(b);
    return true;
  }

  function sendStr(op, bytes) {
    return send(op, 1 + bytes.length, (v, o, u) => {
      v.setUint8(o, bytes.length);
      u.set(bytes, o + 1);
    });
  }

  function cleanName(s) {
    return s.replace(/[^A-Za-z0-9 _.\-]/g, '').trim().slice(0, 16);
  }

  function connect(name) {
    wantName = name;
    resetWorld();
    phase = 'connecting';
    el.joinstate.textContent = 'Ringing the field station...';
    const u = new URL('ws', location.href);
    u.protocol = u.protocol === 'https:' ? 'wss:' : 'ws:';
    let sock;
    try {
      sock = new WebSocket(u.href);
    } catch (e) {
      lostLine('No field station answers at this address.');
      return;
    }
    ws = sock;
    sock.binaryType = 'arraybuffer';
    sock.onopen = () => {
      if (ws !== sock) return;
      el.joinstate.textContent = 'Line open. Signing the roll...';
      sendStr(0x01, enc.encode(name));
    };
    sock.onmessage = (ev) => {
      if (ws !== sock || !(ev.data instanceof ArrayBuffer)) return;
      feed(new Uint8Array(ev.data));
    };
    sock.onclose = () => {
      if (ws !== sock) return;
      ws = null;
      lostLine(phase === 'playing' ? 'The field telephone went quiet.' : 'No answer from the field station.');
    };
    sock.onerror = () => {};
  }

  function lostLine(text) {
    const was = phase;
    phase = 'lost';
    me.joined = false;
    if (was === 'connecting' && !el.join.hidden) {
      el.joinstate.textContent = text + ' Try again.';
      return;
    }
    $('losttext').textContent = text;
    el.lost.hidden = false;
  }

  function resetWorld() {
    feed = makeParser();
    players.clear();
    names.clear();
    bubbles.clear();
    pendingCards.clear();
    floaters.length = 0;
    me.joined = false;
    net.lastTick = -1;
    net.ext = false;
    net.anyFlags = false;
    hot.known = false;
    move.seq = 0;
    move.dx = 0;
    move.dy = 0;
    move.acked = 0;
    move.cx = 0;
    move.cy = 0;
    input.dest = null;
    prof.wallet = 0;
    prof.book = 0;
    prof.dose = 0;
    prof.gear = 0;
    prof.sick = false;
    prof.hot = 0;
    net.sickFall = false;
    prof.lifetime = 0;
    use.seq = 0;
  }

  function makeParser() {
    let rest = new Uint8Array(0);
    return function (chunk) {
      if (rest.length) {
        const m = new Uint8Array(rest.length + chunk.length);
        m.set(rest, 0);
        m.set(chunk, rest.length);
        chunk = m;
      }
      const v = new DataView(chunk.buffer, chunk.byteOffset, chunk.byteLength);
      let o = 0;
      while (chunk.length - o >= 2) {
        const len = v.getUint16(o, true);
        if (len === 0) {
          o = chunk.length;
          break;
        }
        if (chunk.length - o < 2 + len) break;
        try {
          handle(v.getUint8(o + 2), v, o + 3, len - 1);
        } catch (e) {
          console.warn('bad frame', v.getUint8(o + 2), e);
        }
        net.frames++;
        o += 2 + len;
      }
      rest = o < chunk.length ? chunk.slice(o) : new Uint8Array(0);
      flushCards();
    };
  }

  let feed = makeParser();
  const feedLocal = makeParser();

  function readStr(v, o) {
    const n = v.getUint8(o);
    return dec.decode(new Uint8Array(v.buffer, v.byteOffset + o + 1, n));
  }

  function u64(v, o) {
    return Number(v.getBigUint64(o, true));
  }

  function handle(op, v, o, n) {
    const now = performance.now();
    switch (op) {
      case 0x81: {
        me.id = v.getUint32(o, true);
        net.tick = v.getUint32(o + 4, true);
        net.tickAt = now;
        me.x = me.sx = v.getFloat32(o + 8, true);
        me.y = me.sy = v.getFloat32(o + 12, true);
        me.name = readStr(v, o + 16);
        me.joined = true;
        phase = 'playing';
        onWelcome();
        break;
      }
      case 0x82: {
        const cnt = v.getUint16(o + 4, true);
        let q = o + 6;
        for (let i = 0; i < cnt; i++, q += 13) {
          const id = v.getUint32(q, true);
          const x = v.getFloat32(q + 4, true);
          const y = v.getFloat32(q + 8, true);
          const f = v.getUint8(q + 12);
          if (f && !net.anyFlags) markFlags();
          let p = players.get(id);
          if (!p) {
            p = { id, rx: x, ry: y, fx: x, fy: y, tx: x, ty: y, t0: now, dur: 50, last: now - 50, head: (id % 628) / 100, mov: false, hair: id % 3, flags: -1, brig: 0, gear: 0, glow: 0, sick: false };
            players.set(id, p);
          } else {
            p.fx = p.rx;
            p.fy = p.ry;
            p.dur = clamp(now - p.last, 45, 280);
            p.t0 = now;
            p.last = now;
            const ddx = x - p.tx;
            const ddy = y - p.ty;
            if (ddx * ddx + ddy * ddy > 0.2) {
              p.head = Math.atan2(ddy, ddx);
              p.mov = true;
            } else {
              p.mov = false;
            }
            p.tx = x;
            p.ty = y;
          }
          if (p.flags !== f) decodeFlags(p, f);
        }
        break;
      }
      case 0x83: {
        const cnt = v.getUint16(o + 4, true);
        for (let i = 0; i < cnt; i++) {
          const id = v.getUint32(o + 6 + i * 4, true);
          players.delete(id);
          names.delete(id);
          bubbles.delete(id);
        }
        break;
      }
      case 0x84:
        names.set(v.getUint32(o, true), readStr(v, o + 4));
        break;
      case 0x85:
        onResult(v.getUint32(o, true), v.getUint16(o + 4, true), u64(v, o + 6));
        break;
      case 0x86:
        onHotspot(v.getUint32(o, true), v.getFloat32(o + 4, true), v.getFloat32(o + 8, true), v.getFloat32(o + 12, true));
        break;
      case 0x87:
        onTickEnd(now, v.getUint32(o, true), v.getUint32(o + 4, true), v.getFloat32(o + 8, true), v.getFloat32(o + 12, true), v.getUint8(o + 16));
        break;
      case 0x88: {
        const what = v.getUint8(o);
        const why = v.getUint8(o + 1);
        if (what === 0x03 && why === 15) use.last = now - R.useMs + 250;
        break;
      }
      case 0xB0: {
        const hadGear = prof.gear;
        const first = !net.ext;
        markExt();
        shop.sentAt = -1e9;
        const paid = u64(v, o) < prof.wallet;
        prof.wallet = u64(v, o);
        prof.book = v.getUint32(o + 8, true);
        prof.dose = v.getUint16(o + 12, true);
        const count = v.getUint16(o + 14, true);
        prof.gear = Math.min(3, v.getUint8(o + 16));
        prof.brigade = v.getUint8(o + 17) & 7;
        prof.hot = count > 0 ? Math.max(0, R.sickTicks - count) : 0;
        net.drift = 0;
        setSick(v.getUint8(o + 18) !== 0, paid);
        if (paid || first) net.sickFall = prof.sick;
        if (!first && prof.gear > hadGear) {
          toast('Issued: ' + D.gear[prof.gear].name + '.', true);
          Sound.chime(2);
        }
        refreshAll();
        break;
      }
      case 0xB1:
        onSample(v.getUint32(o, true), v.getUint8(o + 4), v.getUint8(o + 5), v.getUint32(o + 6, true), u64(v, o + 10), v.getUint32(o + 18, true));
        break;
      case 0xB2:
        markExt();
        addChat(v.getUint32(o, true), readStr(v, o + 4));
        break;
      case 0xB3: {
        markExt();
        const id = v.getUint32(o, true);
        const who = readStr(v, o + 4);
        const q = o + 5 + v.getUint8(o + 4);
        const tier = v.getUint8(q);
        const spec = v.getUint8(q + 1);
        if (id === me.id || now - radioState.announceAt > 6000) {
          if (id === me.id || now > radioState.holdUntil) {
            radioState.announceAt = now;
            radio('All stations: comrade ' + who + ' has recovered "' + D.specimenName(tier, spec) + '"!', id === me.id, id === me.id);
          }
        }
        break;
      }
      case 0xB4:
        markExt();
        onRound(v, o);
        break;
      case 0xB5: {
        markExt();
        const code = v.getUint8(o);
        const text = D.notices[code] || 'The quartermaster shakes his head.';
        toast(text, false);
        if (code === 4) chatRefused();
        else {
          shop.sentAt = -1e9;
          $('shopnotice').textContent = text;
        }
        Sound.deny();
        break;
      }
      default:
        break;
    }
  }

  const recoverPct = Math.round(R.doseRecover / 100);

  function setSick(sick, treated) {
    if (sick === prof.sick) return;
    prof.sick = sick;
    if (sick) {
      toast('You have fallen sick. Stamps are halved.', false);
      radio('Medic: radiation sickness in the ranks. Treatment is ' + num(R.cureCost) + ' stamps, or keep away from the mutant until the dose is under ' + recoverPct + '%.', false);
      Sound.siren();
    } else if (treated) {
      toast('Treated. Dose down to ' + Math.round(R.cureDose / 100) + '%.', true);
    } else {
      toast('The sickness has passed. Full stamps again.', true);
    }
  }

  function markExt() {
    if (net.ext) return;
    net.ext = true;
    recolor();
  }

  function markFlags() {
    net.anyFlags = true;
    recolor();
  }

  function recolor() {
    for (const p of players.values()) if (p.flags >= 0) decodeFlags(p, p.flags);
    refreshId();
  }

  function onWelcome() {
    el.join.hidden = true;
    el.lost.hidden = true;
    el.hud.hidden = false;
    el.chatlog.textContent = '';
    el.cards.textContent = '';
    logLine('Signed on as ' + me.name + '. Welcome to the Zone, comrade.', 'sys');
    refreshAll();
    try {
      localStorage.setItem('subota.name', me.name);
    } catch (e) {}
  }

  function onHotspot(tick, x, y, r) {
    const first = !hot.known;
    const moved = first || Math.hypot(x - hot.x, y - hot.y) > 1;
    hot.known = true;
    hot.x = x;
    hot.y = y;
    hot.r = r;
    hot.tick = tick;
    hot.seed = World.hash(Math.round(x), Math.round(y), 7);
    hot.at = performance.now();
    if (moved) {
      zone.entered = false;
      zone.told = false;
    }
    refreshYield();
    if (!moved) return;
    if (input.dest && input.dest.mutant) goMutant();
    const sector = World.sectorName(x, y);
    const d = Math.hypot(x - me.sx, y - me.sy);
    const near = World.landmarkNear(x, y);
    const kind = D.mutants[hot.seed % D.mutants.length];
    let text = 'Dispatcher: mutant ' + (first ? 'last seen' : 'sighted') + ' in sector ' + sector;
    if (d > hot.r) text += ', ' + km(d) + ' ' + compassWord(x - me.sx, y - me.sy);
    else text += ', right where you stand';
    if (near) text += ', by ' + near;
    text += '. Field name: the ' + kind + '.';
    radio(text, true);
    el.mutantline.textContent = 'The ' + kind + ', sector ' + sector;
  }

  function km(d) {
    return d >= 1000 ? (d / 1000).toFixed(1) + ' km' : Math.round(d / 10) * 10 + ' m';
  }

  function compassWord(dx, dy) {
    const a = Math.atan2(dy, dx);
    const i = ((Math.round(a / (Math.PI / 4)) % 8) + 8) % 8;
    return ['east', 'south-east', 'south', 'south-west', 'west', 'north-west', 'north', 'north-east'][i];
  }

  function onTickEnd(now, tick, lastSeq, x, y, flags) {
    let dt = net.lastTick < 0 ? 1 : tick - net.lastTick;
    if (dt <= 0) return;
    if (dt > 100) dt = 100;
    net.lastTick = tick;
    net.tick = tick;
    net.tickAt = now;
    me.sx = x;
    me.sy = y;
    if (flags && !net.anyFlags) markFlags();
    if (flags !== me.flags) {
      me.flags = flags;
      if (gameLayer()) {
        setSick((flags & 128) !== 0, false);
        refreshId();
        refreshSick();
        if (!el.canteen.hidden) renderShop();
      }
    }

    const inside = hot.known && Math.hypot(x - hot.x, y - hot.y) <= hot.r;
    const rate = D.gear[myGear()].rate;
    doseGain = inside ? rate : 0;
    prof.dose = clamp(prof.dose + (inside ? rate : net.sickFall ? -R.doseFallSick : -R.doseFall) * dt, 0, R.doseMax);
    net.sickFall = prof.sick;
    if (gameLayer()) {
      const g = (flags >> 5) & 3;
      const lo = [0, 2500, 5000, 8000][g];
      const hi = [2499, 4999, 7999, 10000][g];
      if (prof.dose >= lo && prof.dose <= hi) net.drift = 0;
      else net.drift += dt;
      if (net.drift >= 10) {
        prof.dose = prof.dose < lo ? lo : hi;
        net.drift = 0;
      }
    }
    if (prof.dose >= R.doseSick) prof.hot = Math.min(R.sickTicks, prof.hot + dt);
    else prof.hot = 0;
    refreshDose();
    refreshYield();

    if (lastSeq === move.seq) {
      if (move.acked !== move.seq) {
        move.acked = move.seq;
        const sample = clamp((now - move.sentAt - 25) / 1000, 0, 0.5);
        move.lead = move.hasLead ? move.lead * 0.75 + sample * 0.25 : sample;
        move.hasLead = true;
      }
      const tx = clamp(x + move.dx * R.speed * move.lead, 0, R.world);
      const ty = clamp(y + move.dy * R.speed * move.lead, 0, R.world);
      const ex = tx - me.x;
      const ey = ty - me.y;
      const e2 = ex * ex + ey * ey;
      if (e2 > 90 * 90) {
        me.x = tx;
        me.y = ty;
        move.cx = 0;
        move.cy = 0;
      } else if (e2 > 0.35 * 0.35) {
        move.cx = ex;
        move.cy = ey;
      } else {
        move.cx = 0;
        move.cy = 0;
      }
    } else if (now - move.sentAt > 1500) {
      me.x = x;
      me.y = y;
    }
  }

  function onResult(seq, tier, balance) {
    prof.lifetime = balance;
    if (!net.ext) prof.wallet = balance;
    const t = D.tiers[tier] || D.tiers[0];
    pendingCards.set(seq, { seq, tier, name: null, gained: t.reward, fresh: false, el: null });
    floaters.push({ x: me.x, y: me.y - 4, text: '+' + t.reward, color: t.color, t0: performance.now(), big: tier >= 2 });
    Sound.chime(tier);
    refreshPurse(true);
  }

  function onSample(seq, tier, spec, gained, wallet, book) {
    markExt();
    const lost = (tier & 128) !== 0;
    tier = Math.min(5, tier & 127);
    const bit = 1 << D.bookIndex(tier, spec);
    const fresh = (prof.book & bit) === 0 && (book & bit) !== 0;
    const before = D.titleFor(D.popcount(prof.book));
    prof.wallet = wallet;
    prof.book = book >>> 0;
    const after = D.titleFor(D.popcount(prof.book));
    let c = pendingCards.get(seq);
    if (!c) {
      c = { seq, tier, name: null, gained, fresh, lost, el: null };
      pendingCards.set(seq, c);
    }
    c.tier = tier;
    c.name = D.specimenName(tier, spec);
    c.gained = gained;
    c.fresh = fresh;
    c.lost = lost;
    if (c.el) fillCard(c);
    for (let i = floaters.length - 1; i >= 0 && i >= floaters.length - 3; i--) {
      if (floaters[i].seq === undefined && floaters[i].text === '+' + (D.tiers[tier] || D.tiers[0]).reward) {
        floaters[i].text = '+' + gained;
        floaters[i].seq = seq;
        break;
      }
    }
    if (after !== before) {
      toast('Promoted: ' + after.name + '.', true);
      logLine('The institute confers on you the title of ' + after.name + '.', 'sys');
      Sound.chime(4);
    }
    refreshPurse(true);
    refreshId();
    if (!el.book.hidden) renderBook();
    if (!el.canteen.hidden) renderShop();
  }

  function fillCard(c) {
    const t = D.tiers[c.tier] || D.tiers[0];
    c.el.style.borderLeftColor = t.color;
    c.el.className = 'card' + (c.tier >= 3 ? ' big' : '') + (c.fresh ? ' new' : '') + (c.lost ? ' lost' : '');
    c.el.children[0].firstChild.textContent = t.name;
    c.el.children[0].lastChild.textContent = c.lost ? (c.tier >= R.zoneTier ? 'outside' : 'degraded') : c.fresh ? 'new entry' : '';
    c.el.children[1].textContent = c.name || t.name + ' sample';
    c.el.children[2].textContent = '+' + num(c.gained) + (c.gained === 1 ? ' stamp' : ' stamps') + (c.lost ? ', paid as ' + D.tiers[R.degradedTier].name : '') + (prof.sick ? ' (sick: halved)' : '');
  }

  function flushCards() {
    for (const c of pendingCards.values()) {
      if (c.el) continue;
      const d = document.createElement('div');
      const a = document.createElement('div');
      a.className = 'tier';
      a.appendChild(document.createElement('span'));
      a.appendChild(document.createElement('em'));
      const b = document.createElement('div');
      b.className = 'what';
      const g = document.createElement('div');
      g.className = 'gain';
      d.appendChild(a);
      d.appendChild(b);
      d.appendChild(g);
      c.el = d;
      fillCard(c);
      el.cards.insertBefore(d, el.cards.firstChild);
      while (el.cards.children.length > 5) el.cards.removeChild(el.cards.lastChild);
      const life = 2300 + c.tier * 1500;
      setTimeout(() => d.classList.add('out'), life);
      setTimeout(() => {
        if (d.parentNode) d.parentNode.removeChild(d);
        pendingCards.delete(c.seq);
      }, life + 520);
    }
  }

  function onRound(v, o) {
    const period = v.getUint32(o, true);
    const totals = [];
    for (let i = 0; i < 8; i++) totals.push(v.getUint32(o + 4 + i * 4, true));
    const winner = v.getUint8(o + 36);
    const yours = v.getUint32(o + 37, true);
    const bestId = v.getUint32(o + 41, true);
    const bestScore = v.getUint32(o + 45, true);
    const bestName = readStr(v, o + 49);
    const order = totals.map((t, i) => ({ t, i })).sort((a, b) => b.t - a.t || a.i - b.i);
    const body = $('boardbody');
    body.textContent = '';
    const mine = myBrigade();
    order.forEach((r, k) => {
      const row = document.createElement('div');
      row.className = 'rank' + (r.i === mine ? ' mine' : '') + (r.i === winner && r.t > 0 ? ' win' : '');
      const sw = document.createElement('span');
      sw.className = 'sw';
      sw.style.background = D.brigades[r.i].color;
      const nm = document.createElement('span');
      nm.className = 'nm';
      nm.textContent = (k + 1) + '. ' + D.brigades[r.i].name;
      const sc = document.createElement('span');
      sc.textContent = String(r.t);
      row.appendChild(sw);
      row.appendChild(nm);
      row.appendChild(sc);
      body.appendChild(row);
    });
    const note = document.createElement('div');
    note.className = 'boardnote';
    note.textContent = 'Stamps per volunteer, brigade average. Your contribution: ' + yours + ', ' + D.brigades[mine].name + ' averaged ' + totals[mine] + '. ' +
      (bestScore > 0 ? 'Shock worker of the round: ' + (bestId === me.id ? 'you, ' : '') + bestName + ' with ' + bestScore + '.' : 'Nobody brought anything in.');
    body.appendChild(note);
    $('boardtitle').textContent = 'Round ' + (period + 1) + ' report';
    el.board.hidden = !(el.book.hidden && el.canteen.hidden);
    clearTimeout(boardTimer);
    boardTimer = setTimeout(() => {
      el.board.hidden = true;
    }, 9000);
    const top = order[0];
    logLine('Dispatcher: round ' + (period + 1) + ' closed. ' + (top.t > 0 ? 'Brigade ' + D.brigades[winner].name + ' takes the pennant.' : 'No samples delivered.'), 'sys');
  }

  const radioState = { announceAt: -1e9, holdUntil: 0 };
  const zone = { entered: false, told: false };

  function radio(text, sound, log) {
    if (log !== false) radioState.holdUntil = performance.now() + 7000;
    el.radioline.textContent = text;
    el.radioline.classList.remove('fresh');
    void el.radioline.offsetWidth;
    el.radioline.classList.add('fresh');
    if (log !== false) logLine(text, 'sys');
    if (sound) Sound.blip();
  }

  function logLine(text, cls, who, color) {
    const d = document.createElement('div');
    if (cls) d.className = cls;
    if (who) {
      const s = document.createElement('span');
      s.className = 'who';
      s.style.color = color;
      s.textContent = who + ': ';
      d.appendChild(s);
    }
    d.appendChild(document.createTextNode(text));
    el.chatlog.appendChild(d);
    while (el.chatlog.children.length > 9) el.chatlog.removeChild(el.chatlog.firstChild);
    setTimeout(() => d.classList.add('old'), 12000);
    return d;
  }

  function addChat(id, text) {
    const now = performance.now();
    if (id === me.id && text === chat.mine && now - chat.mineAt < 4000 && chat.echo) {
      chat.echo = false;
      return;
    }
    let who = id === me.id ? me.name : names.get(id) || 'Volunteer';
    let brig = id === me.id ? myBrigade() : 0;
    const p = players.get(id);
    if (p) brig = p.brig;
    bubbles.set(id, { text, until: now + 4500 + text.length * 40, lines: wrap(text) });
    return logLine(text, '', who, D.brigades[brig].color);
  }

  function chatRefused() {
    if (!chat.echo) return;
    chat.echo = false;
    bubbles.delete(me.id);
    if (chat.line) chat.line.classList.add('unheard');
    chat.line = null;
  }

  function wrap(text) {
    const words = text.split(' ');
    const lines = [];
    let cur = '';
    for (const w of words) {
      if (cur && (cur + ' ' + w).length > 26) {
        lines.push(cur);
        cur = w;
      } else {
        cur = cur ? cur + ' ' + w : w;
      }
      while (cur.length > 28) {
        lines.push(cur.slice(0, 28));
        cur = cur.slice(28);
      }
    }
    if (cur) lines.push(cur);
    return lines.slice(0, 4);
  }

  function sendChat(raw) {
    const now = performance.now();
    let text = raw.replace(/[\u0000-\u001f\u007f]/g, ' ').trim();
    if (!text) return true;
    if (now - chat.last < R.chatMs + R.chatSlack) {
      toast(D.notices[4], false);
      return false;
    }
    let bytes = enc.encode(text);
    while (bytes.length > R.chatBytes) {
      text = Array.from(text).slice(0, -1).join('');
      bytes = enc.encode(text);
    }
    if (!sendStr(0xA0, bytes)) return false;
    chat.last = now;
    chat.mine = text;
    chat.mineAt = now;
    chat.echo = false;
    chat.line = addChat(me.id, text);
    chat.echo = true;
    return true;
  }

  function toast(text, good) {
    el.toast.textContent = text;
    el.toast.className = 'on' + (good ? ' good' : '');
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => {
      el.toast.className = good ? 'good' : '';
    }, 2600);
  }

  function refreshAll() {
    refreshId();
    refreshPurse(false);
    refreshYield();
    refreshDose();
    refreshSick();
    if (!el.book.hidden) renderBook();
    if (!el.canteen.hidden) renderShop();
  }

  function refreshId() {
    const b = D.brigades[myBrigade()];
    el.idstripe.style.background = b.color;
    el.idname.textContent = me.name || 'Volunteer';
    el.idtitle.textContent = D.titleFor(D.popcount(prof.book)).name;
    el.idbrigade.textContent = '';
    el.idbrigade.appendChild(document.createTextNode('Brigade '));
    const s = document.createElement('b');
    s.style.color = b.color;
    s.textContent = b.name;
    el.idbrigade.appendChild(s);
    el.idgear.textContent = D.gear[myGear()].name;
  }

  function refreshPurse(bump) {
    const w = num(prof.wallet);
    if (el.wallet.textContent !== w) {
      el.wallet.textContent = w;
      if (bump) {
        el.wallet.classList.remove('bump');
        void el.wallet.offsetWidth;
        el.wallet.classList.add('bump');
      }
    }
    el.lifetime.textContent = 'lifetime total ' + num(prof.lifetime);
  }

  function refreshYield() {
    let key = -1;
    if (net.ext && hot.known) {
      const y = D.yieldAt(me.sx - hot.x, me.sy - hot.y);
      key = (y.inside ? 1000000 : 0) + y.pay * 1000 + y.keep;
      if (y.inside) {
        zone.entered = true;
      } else if (zone.entered && !zone.told && performance.now() > radioState.holdUntil) {
        zone.told = true;
        radio('Outside the ring: rarest find is lost.', false, false);
      }
    }
    if (key === lastHudYield) return;
    lastHudYield = key;
    if (key < 0) {
      el.yield.textContent = '';
      return;
    }
    const inside = key >= 1000000;
    const pay = Math.floor(key / 1000) % 1000;
    const keep = key % 1000;
    el.yield.textContent = 'Pay ' + pay + '% \u00b7 top finds ' + keep + '%';
    el.yield.title = inside ? 'Inside the ring every find is safe.' : 'Outside the ring the rarest find cannot be secured.';
    el.yield.className = inside ? 'full' : pay <= 40 ? 'stale' : '';
  }

  function refreshDose() {
    const pct = Math.floor(prof.dose / 100);
    const rest = prof.sick && doseGain === 0 && net.ext ? Math.max(1, Math.ceil((prof.dose - R.doseRecover) / R.doseFallSick / 20)) : 0;
    const left = prof.sick ? -1 : prof.dose >= R.doseSick ? Math.ceil((R.sickTicks - prof.hot) / 20) : -2;
    const key = pct * 1000 + left + (prof.sick ? 500000 : 0) + rest * 1000000;
    if (key === lastHudDose) return;
    lastHudDose = key;
    el.dosefill.style.width = pct + '%';
    el.dosefill.className = pct >= 50 ? 'high' : '';
    el.dosetext.textContent = 'Dose ' + pct + '%';
    el.dosewarn.textContent = prof.sick ? (rest ? 'SICK \u00b7 ' + rest + ' s' : 'SICK') : left >= 0 ? (net.ext ? 'sick in ' + left + ' s' : 'over the limit') : '';
    const t = prof.sick ? 0.62 : clamp((pct - 25) / 75, 0, 1);
    el.tint.style.opacity = t.toFixed(2);
  }

  function refreshSick() {
    el.sickbox.hidden = !prof.sick;
    el.tint.classList.toggle('sick', prof.sick);
    lastHudDose = -1;
    refreshDose();
  }

  function renderBook() {
    const count = D.popcount(prof.book);
    const cur = D.titleFor(count);
    const next = D.nextTitle(count);
    $('bookmeta').innerHTML = '';
    const meta = $('bookmeta');
    meta.appendChild(document.createTextNode('Catalogued '));
    const b = document.createElement('b');
    b.textContent = count + ' of ' + D.total;
    meta.appendChild(b);
    meta.appendChild(document.createTextNode(' specimens. Title: ' + cur.name + (next ? '. ' + (next.at - count) + ' more for ' + next.name + '.' : '. The book is complete.') + ' ' + D.tiers[R.topTier].name + ' and better are entered only when they arrive undegraded: collect them inside the mutant\'s ring. ' + D.tiers[R.zoneTier].name + ' finds survive nowhere else.'));
    const ladder = $('ladder');
    ladder.textContent = '';
    for (const t of D.titles) {
      const r = document.createElement('span');
      r.className = 'rung' + (t === cur ? ' now' : count >= t.at ? ' done' : '');
      r.textContent = t.name;
      const i = document.createElement('i');
      i.textContent = String(t.at);
      r.appendChild(i);
      ladder.appendChild(r);
    }
    const grid = $('bookgrid');
    grid.textContent = '';
    D.specimens.forEach((row, tier) => {
      const t = D.tiers[tier];
      const block = document.createElement('div');
      block.className = 'tierblock';
      const head = document.createElement('div');
      head.className = 'tierhead';
      head.style.background = t.color;
      let have = 0;
      row.forEach((_, i) => {
        if (prof.book & (1 << D.bookIndex(tier, i))) have++;
      });
      const l = document.createElement('span');
      l.textContent = t.name + ' ' + have + '/' + row.length;
      const r = document.createElement('span');
      r.textContent = num(t.reward) + (t.reward === 1 ? ' stamp' : ' stamps');
      head.appendChild(l);
      head.appendChild(r);
      block.appendChild(head);
      const list = document.createElement('div');
      list.className = 'speclist';
      row.forEach((name, i) => {
        const idx = D.bookIndex(tier, i);
        const found = (prof.book & (1 << idx)) !== 0;
        const s = document.createElement('div');
        s.className = 'spec' + (found ? ' found' : '');
        const dot = document.createElement('span');
        dot.className = 'dot';
        if (found) dot.style.background = t.color;
        const nm = document.createElement('span');
        nm.textContent = found ? name : 'not yet catalogued';
        const num = document.createElement('span');
        num.className = 'num';
        num.textContent = 'No. ' + String(idx + 1).padStart(2, '0');
        s.appendChild(dot);
        s.appendChild(nm);
        s.appendChild(num);
        list.appendChild(s);
      });
      block.appendChild(list);
      grid.appendChild(block);
    });
  }

  const gearArt = [
    '',
    '<svg viewBox="0 0 54 54"><circle cx="27" cy="22" r="13" fill="#e2c9a6" stroke="#23261a" stroke-width="2"/><path d="M15 24 Q27 40 39 24 Q27 18 15 24Z" fill="#f4f1e6" stroke="#23261a" stroke-width="2"/><path d="M14 24 L6 18 M40 24 L48 18" stroke="#23261a" stroke-width="2"/><circle cx="27" cy="28" r="3" fill="#b9b6a6"/><path d="M12 50 Q27 36 42 50" fill="none" stroke="#23261a" stroke-width="2"/></svg>',
    '<svg viewBox="0 0 54 54"><circle cx="27" cy="11" r="7" fill="#e2c9a6" stroke="#23261a" stroke-width="2"/><path d="M16 20 L38 20 L42 50 L12 50 Z" fill="#4a5560" stroke="#23261a" stroke-width="2"/><path d="M20 20 L20 12 M34 20 L34 12" stroke="#23261a" stroke-width="2"/><path d="M19 30 L35 30 M18 38 L36 38" stroke="#7d8892" stroke-width="2"/></svg>',
    '<svg viewBox="0 0 54 54"><path d="M14 22 Q27 2 40 22 L43 50 L11 50 Z" fill="#efe39a" stroke="#23261a" stroke-width="2"/><rect x="18" y="14" width="18" height="10" rx="4" fill="#22303a" stroke="#23261a" stroke-width="2"/><rect x="21" y="32" width="12" height="9" fill="#f7f1dd" stroke="#23261a" stroke-width="1.6"/><path d="M27 41 L27 35 L31 33" stroke="#d8402c" stroke-width="1.6" fill="none"/></svg>'
  ];

  function renderShop() {
    const g = myGear();
    $('shopmeta').innerHTML = '';
    const meta = $('shopmeta');
    meta.appendChild(document.createTextNode('In your pocket: '));
    const b = document.createElement('b');
    b.textContent = num(prof.wallet) + (prof.wallet === 1 ? ' stamp' : ' stamps');
    meta.appendChild(b);
    meta.appendChild(document.createTextNode('. Gear is issued in order and worn at once. Unprotected dose near the mutant: 100% in ' + Math.round(R.doseMax / D.gear[0].rate / 20) + ' s.'));
    const grid = $('shopgrid');
    grid.textContent = '';
    for (let t = 1; t <= 3; t++) {
      const item = D.gear[t];
      const card = document.createElement('div');
      card.className = 'gearcard' + (g >= t ? ' owned' : g < t - 1 ? ' locked' : '');
      card.innerHTML = gearArt[t];
      const h = document.createElement('h3');
      h.textContent = item.name;
      const p = document.createElement('p');
      p.textContent = item.effect;
      const pr = document.createElement('div');
      pr.className = 'price';
      pr.textContent = num(item.price) + ' stamps';
      const btn = document.createElement('button');
      btn.type = 'button';
      if (g >= t) {
        btn.textContent = 'Issued';
        btn.disabled = true;
      } else if (g < t - 1) {
        btn.textContent = 'Needs ' + D.gear[t - 1].short.toLowerCase();
        btn.disabled = true;
      } else {
        btn.textContent = prof.wallet >= item.price ? 'Requisition' : 'Short ' + num(item.price - prof.wallet);
        if (prof.wallet < item.price) btn.className = 'short';
        btn.disabled = false;
        btn.addEventListener('click', () => {
          if (shopBusy()) return;
          $('shopnotice').textContent = '';
          if (!send(0xA1, 1, (v, o) => v.setUint8(o, t))) return;
          shop.sentAt = performance.now();
          if (!net.ext) $('shopnotice').textContent = 'The quartermaster is out. Try again later.';
        });
      }
      card.appendChild(h);
      card.appendChild(p);
      card.appendChild(pr);
      card.appendChild(btn);
      grid.appendChild(card);
    }
    const cure = $('shopcure');
    cure.textContent = '';
    const s = document.createElement('span');
    s.textContent = prof.sick ? 'Medical post: you are sick and earning half. Treatment brings the dose down to ' + Math.round(R.cureDose / 100) + '% at once. Otherwise it passes once the dose drains under ' + recoverPct + '%, away from the mutant.' : 'Medical post: treatment for radiation sickness, ' + num(R.cureCost) + ' stamps. You are fit for duty.';
    const btn = document.createElement('button');
    btn.type = 'button';
    btn.textContent = 'Treatment (' + num(R.cureCost) + ')';
    btn.disabled = !prof.sick;
    btn.addEventListener('click', cure_);
    cure.appendChild(s);
    cure.appendChild(btn);
  }

  function cure_() {
    if (shopBusy()) return;
    $('shopnotice').textContent = '';
    if (send(0xA2, 0, null)) shop.sentAt = performance.now();
  }

  function shopBusy() {
    return net.ext && performance.now() - shop.sentAt < 1500;
  }

  function togglePanel(which) {
    const node = which === 'book' ? el.book : el.canteen;
    const other = which === 'book' ? el.canteen : el.book;
    other.hidden = true;
    el.board.hidden = true;
    node.hidden = !node.hidden;
    if (!node.hidden) {
      if (which === 'book') renderBook();
      else {
        $('shopnotice').textContent = '';
        renderShop();
      }
    }
  }

  function tryUse() {
    if (!me.joined) return;
    const now = performance.now();
    if (now - use.last < R.useMs + 30) return;
    use.seq++;
    if (!send(0x03, 4, (v, o) => v.setUint32(o, use.seq, true))) return;
    use.last = now;
    use.pulse = now;
  }

  function sendMove(dx, dy, now) {
    move.seq++;
    move.dx = dx;
    move.dy = dy;
    move.sentAt = now;
    move.cx = 0;
    move.cy = 0;
    send(0x02, 12, (v, o) => {
      v.setUint32(o, move.seq, true);
      v.setFloat32(o + 4, dx, true);
      v.setFloat32(o + 8, dy, true);
    });
  }

  function wantedDir() {
    let x = 0;
    let y = 0;
    const k = input.keys;
    if (k.has('KeyW') || k.has('ArrowUp')) y -= 1;
    if (k.has('KeyS') || k.has('ArrowDown')) y += 1;
    if (k.has('KeyA') || k.has('ArrowLeft')) x -= 1;
    if (k.has('KeyD') || k.has('ArrowRight')) x += 1;
    if (x || y) {
      input.dest = null;
      const l = Math.hypot(x, y);
      return [x / l, y / l];
    }
    if (input.stick) {
      input.dest = null;
      const l = Math.hypot(input.sx, input.sy);
      if (l < 0.22) return [0, 0];
      return [input.sx / l, input.sy / l];
    }
    if (input.dest) {
      const dx = input.dest.x - me.x;
      const dy = input.dest.y - me.y;
      const l = Math.hypot(dx, dy);
      if (l < (input.dest.near || 3)) {
        input.dest = null;
        return [0, 0];
      }
      return [dx / l, dy / l];
    }
    return [0, 0];
  }

  function steer(now) {
    if (!me.joined) return;
    const d = wantedDir();
    const zeroNow = d[0] === 0 && d[1] === 0;
    const zeroWas = move.dx === 0 && move.dy === 0;
    if (zeroNow && zeroWas) return;
    if (zeroNow !== zeroWas) {
      sendMove(d[0], d[1], now);
      return;
    }
    const dot = d[0] * move.dx + d[1] * move.dy;
    if (dot < 0.9990 && now - move.sentAt > 66) sendMove(d[0], d[1], now);
  }

  function goMutant() {
    if (!hot.known || !me.joined) return;
    const a = World.rnd(me.id, hot.tick, 9) * TAU;
    const r = 20 + World.rnd(me.id, hot.tick, 10) * 90;
    input.dest = { x: clamp(hot.x + Math.cos(a) * r, 0, R.world), y: clamp(hot.y + Math.sin(a) * r, 0, R.world), near: 4, mutant: true };
  }

  function resize() {
    view.w = window.innerWidth;
    view.h = window.innerHeight;
    view.dpr = Math.min(window.devicePixelRatio || 1, 2);
    canvas.width = Math.round(view.w * view.dpr);
    canvas.height = Math.round(view.h * view.dpr);
    view.scale = clamp(Math.sqrt(view.w * view.h) / 390, 1.9, 3.4);
    const f = document.createElement('canvas');
    f.width = Math.max(2, Math.round(view.w / 2));
    f.height = Math.max(2, Math.round(view.h / 2));
    const g = f.getContext('2d');
    const r0 = R.view * view.scale / 2;
    const grad = g.createRadialGradient(f.width / 2, f.height / 2, r0 * 0.9, f.width / 2, f.height / 2, r0 * 1.35);
    grad.addColorStop(0, 'rgba(12,15,9,0)');
    grad.addColorStop(0.45, 'rgba(12,15,9,0.34)');
    grad.addColorStop(1, 'rgba(12,15,9,0.66)');
    g.fillStyle = grad;
    g.fillRect(0, 0, f.width, f.height);
    view.fog = f;
    if (!view.mini) view.mini = World.minimap(150);
  }

  function screenToWorld(px, py) {
    return { x: clamp(me.x + (px - view.w / 2) / view.scale, 0, R.world), y: clamp(me.y + (py - view.h / 2) / view.scale, 0, R.world) };
  }

  function compassSpot() {
    if (!hot.known) return null;
    const dx = hot.x - me.x;
    const dy = hot.y - me.y;
    const d = Math.hypot(dx, dy);
    const mx = view.w / 2 - 30;
    const my = view.h / 2 - 30;
    if (Math.abs(dx) * view.scale < mx && Math.abs(dy) * view.scale < my) return null;
    const rad = Math.min(view.w, view.h) * 0.36;
    return { x: view.w / 2 + dx / d * rad, y: view.h / 2 + dy / d * rad, a: Math.atan2(dy, dx), d };
  }

  function drawMutant(now, px) {
    const x = hot.x;
    const y = hot.y;
    const r = hot.r;
    const t = now;
    ctx.fillStyle = 'rgba(150,255,80,0.075)';
    ctx.beginPath();
    ctx.arc(x, y, r, 0, TAU);
    ctx.fill();
    ctx.fillStyle = 'rgba(150,255,80,0.06)';
    ctx.beginPath();
    ctx.arc(x, y, r * 0.55, 0, TAU);
    ctx.fill();

    ctx.lineWidth = 1.1;
    for (let i = 0; i < 3; i++) {
      const f = (t / 3200 + i / 3) % 1;
      ctx.strokeStyle = 'rgba(180,255,110,' + ((1 - f) * 0.3).toFixed(3) + ')';
      ctx.beginPath();
      ctx.arc(x, y, 14 + f * (r - 14), 0, TAU);
      ctx.stroke();
    }
    const pulse = 0.55 + 0.25 * Math.sin(t / 420);
    ctx.strokeStyle = 'rgba(190,255,110,' + pulse.toFixed(3) + ')';
    ctx.lineWidth = 1.8;
    ctx.setLineDash([9, 6]);
    ctx.lineDashOffset = -t / 90;
    ctx.beginPath();
    ctx.arc(x, y, r, 0, TAU);
    ctx.stroke();
    ctx.setLineDash([]);
    ctx.lineDashOffset = 0;

    ctx.fillStyle = 'rgba(200,255,130,0.5)';
    ctx.beginPath();
    for (let i = 0; i < 70; i++) {
      const a = i * 2.399963 + t * 0.00006 * (1 + (i % 3));
      const rr = r * Math.sqrt(((i * 0.618034) % 1)) * (0.96 + 0.04 * Math.sin(t / 900 + i));
      const sx = x + Math.cos(a) * rr;
      const sy = y + Math.sin(a) * rr - ((t / 60 + i * 13) % 14);
      ctx.moveTo(sx + 0.7, sy);
      ctx.arc(sx, sy, 0.7, 0, TAU);
    }
    ctx.fill();

    const seed = hot.seed;
    const limbs = 5 + seed % 4;
    const born = clamp((now - hot.at) / 900, 0, 1);
    const size = 9 + (seed >>> 4) % 4;
    ctx.lineCap = 'round';
    for (let pass = 0; pass < 2; pass++) {
      ctx.strokeStyle = pass === 0 ? '#151c10' : 'rgba(150,255,90,0.55)';
      ctx.lineWidth = pass === 0 ? 3.2 : 0.8;
      ctx.beginPath();
      for (let i = 0; i < limbs; i++) {
        const a = i / limbs * TAU + (seed % 100) / 50 + Math.sin(t / 1300 + i) * 0.25;
        const len = (size + 9 + ((seed >>> (i + 6)) % 9)) * born;
        const bend = Math.sin(t / 520 + i * 1.7) * 7;
        const ex = x + Math.cos(a) * len;
        const ey = y + Math.sin(a) * len;
        const mx = x + Math.cos(a) * len * 0.55 - Math.sin(a) * bend;
        const my = y + Math.sin(a) * len * 0.55 + Math.cos(a) * bend;
        ctx.moveTo(x, y);
        ctx.quadraticCurveTo(mx, my, ex, ey);
      }
      ctx.stroke();
    }
    ctx.lineCap = 'butt';
    const breath = 1 + 0.06 * Math.sin(t / 380);
    ctx.fillStyle = 'rgba(0,0,0,0.3)';
    ctx.beginPath();
    ctx.ellipse(x + 2.5, y + 3.5, size * breath * born, size * 0.85 * breath * born, 0, 0, TAU);
    ctx.fill();
    ctx.fillStyle = '#1b2414';
    ctx.beginPath();
    ctx.arc(x, y, size * breath * born, 0, TAU);
    ctx.arc(x + size * 0.55, y - size * 0.35, size * 0.6 * born, 0, TAU);
    ctx.arc(x - size * 0.5, y + size * 0.4, size * 0.55 * born, 0, TAU);
    ctx.fill();
    ctx.fillStyle = '#2e3d1f';
    ctx.beginPath();
    ctx.arc(x - size * 0.15, y - size * 0.15, size * 0.62 * breath * born, 0, TAU);
    ctx.fill();
    const eyes = 2 + (seed >>> 9) % 4;
    const blink = (t % 3700) < 140 ? 0.25 : 1;
    ctx.fillStyle = '#dcff78';
    ctx.beginPath();
    for (let i = 0; i < eyes; i++) {
      const a = (seed % 17) + i * 1.9;
      const d = size * (0.2 + 0.12 * i);
      const ex = x + Math.cos(a) * d;
      const ey = y + Math.sin(a) * d;
      ctx.moveTo(ex + 1.1, ey);
      ctx.ellipse(ex, ey, 1.1 * born, 1.1 * blink * born, 0, 0, TAU);
    }
    ctx.fill();
  }

  const brigFill = D.brigades.map((b) => b.color);
  const brigDark = D.brigades.map((b) => b.dark);
  const hairs = ['#3a2a1c', '#7a5a34', '#c9a565'];

  function drawPlayers(now, x0, y0, x1, y1) {
    vis.length = 0;
    for (const p of players.values()) {
      let a = (now - p.t0) / p.dur;
      if (a > 1) a = 1;
      p.rx = p.fx + (p.tx - p.fx) * a;
      p.ry = p.fy + (p.ty - p.fy) * a;
      if (a >= 1 && now - p.last > 320) p.mov = false;
      if (p.rx < x0 - 9 || p.rx > x1 + 9 || p.ry < y0 - 9 || p.ry > y1 + 9) continue;
      if (p.sick) {
        p.dx = p.rx + Math.sin(now / 95 + p.id) * 0.45;
        p.dy = p.ry;
      } else {
        p.dx = p.rx;
        p.dy = p.ry;
      }
      p.rot = p.head;
      vis.push(p);
    }
    const self = selfFigure;
    self.id = me.id;
    self.rx = self.dx = me.x;
    self.ry = self.dy = me.y;
    if (prof.sick) self.dx += Math.sin(now / 95) * 0.45;
    self.head = me.head;
    self.mov = me.moving;
    self.rot = me.head;
    self.brig = myBrigade();
    self.gear = myGear();
    self.sick = prof.sick;
    self.glow = gameLayer() ? (me.flags >> 5) & 3 : prof.dose < 2500 ? 0 : prof.dose < 5000 ? 1 : prof.dose < 8000 ? 2 : 3;
    self.hair = me.id % 3;
    vis.push(self);

    const n = vis.length;
    if (!atlas.canvas || atlas.k !== view.scale * view.dpr) atlasReset();
    const beat = 1 + Math.sin(now / 160) * 0.07;
    ctx.imageSmoothingEnabled = false;
    for (let i = 0; i < n; i++) {
      const p = vis[i];
      if (!p.glow) continue;
      const gc = atlas.glowSize[p.glow];
      const size = p.glow === 3 ? gc / atlas.k * beat : gc / atlas.k;
      ctx.drawImage(atlas.glow, atlas.glowAt[p.glow], 0, gc, gc, p.dx - size / 2, p.dy - size / 2, size, size);
    }
    ctx.imageSmoothingEnabled = true;

    ctx.strokeStyle = '#ffffff';
    ctx.lineWidth = 0.7;
    ctx.beginPath();
    ctx.arc(self.dx, self.dy, 4.6, 0, TAU);
    ctx.stroke();

    const u = atlas.cell / atlas.k;
    const half = u / 2;
    const c = atlas.cell;
    for (let i = 0; i < n; i++) figureSlot(vis[i]);
    for (let i = 0; i < n; i++) {
      const p = vis[i];
      const slot = p.sgen === atlas.gen ? p.slot : figureSlot(p);
      ctx.drawImage(atlas.canvas, (slot % atlas.cols) * c, Math.floor(slot / atlas.cols) * c, c, c, p.dx - half, p.dy - half, u, u);
    }

    let any = false;
    ctx.beginPath();
    for (let i = 0; i < n; i++) {
      const p = vis[i];
      if (!p.sick) continue;
      any = true;
      ctx.rect(p.dx - 0.45, p.dy - 6.4, 0.9, 2.7);
      ctx.rect(p.dx - 1.35, p.dy - 5.5, 2.7, 0.9);
    }
    if (any) {
      ctx.fillStyle = '#ff4a3a';
      ctx.fill();
    }
  }

  const atlas = { canvas: null, g: null, glow: null, k: 0, cell: 0, cols: 0, next: 0, gen: 0, glowSize: [0, 0, 0, 0], glowAt: [0, 0, 0, 0], map: new Map() };

  function atlasReset() {
    const k = view.scale * view.dpr;
    atlas.k = k;
    atlas.cell = Math.ceil(8.8 * k);
    atlas.cols = Math.floor(2048 / atlas.cell);
    if (!atlas.canvas) {
      atlas.canvas = document.createElement('canvas');
      atlas.canvas.width = 2048;
      atlas.canvas.height = 2048;
      atlas.g = atlas.canvas.getContext('2d');
    }
    atlas.g.setTransform(1, 0, 0, 1, 0, 0);
    atlas.g.clearRect(0, 0, 2048, 2048);
    atlas.map.clear();
    atlas.next = 0;
    atlas.gen++;
    const radius = [0, 4.6, 5.6, 7];
    const alpha = [0, 0.34, 0.5, 0.7];
    const gl = document.createElement('canvas');
    let at = 0;
    for (let i = 1; i <= 3; i++) {
      atlas.glowSize[i] = Math.ceil(radius[i] * 2 * k);
      atlas.glowAt[i] = at;
      at += atlas.glowSize[i];
    }
    gl.width = at;
    gl.height = atlas.glowSize[3];
    const g = gl.getContext('2d');
    for (let i = 1; i <= 3; i++) {
      const gc = atlas.glowSize[i];
      const cx = atlas.glowAt[i] + gc / 2;
      const grad = g.createRadialGradient(cx, gc / 2, 0, cx, gc / 2, gc / 2);
      grad.addColorStop(0, 'rgba(170,255,96,' + alpha[i] + ')');
      grad.addColorStop(0.6, 'rgba(150,255,90,' + (alpha[i] * 0.7).toFixed(3) + ')');
      grad.addColorStop(1, 'rgba(150,255,90,0)');
      g.fillStyle = grad;
      g.fillRect(atlas.glowAt[i], 0, gc, gc);
    }
    atlas.glow = gl;
  }

  function figureSlot(p) {
    const step = ((Math.round(p.rot * 16 / TAU) % 16) + 16) % 16;
    const kind = p.gear === 3 ? 3 : p.sick ? 4 : p.hair;
    const key = step | (p.brig << 4) | (p.gear << 7) | (kind << 9);
    if (p.skey === key && p.sgen === atlas.gen) return p.slot;
    let slot = atlas.map.get(key);
    if (slot === undefined) {
      if (atlas.next >= atlas.cols * atlas.cols) atlasReset();
      slot = atlas.next++;
      atlas.map.set(key, slot);
      paintFigure(slot, step * TAU / 16, p.brig, p.gear, kind);
    }
    p.skey = key;
    p.sgen = atlas.gen;
    p.slot = slot;
    return slot;
  }

  function paintFigure(slot, rot, brig, gear, kind) {
    const g = atlas.g;
    const c = atlas.cell;
    const k = atlas.k;
    g.setTransform(k, 0, 0, k, (slot % atlas.cols) * c + c / 2, Math.floor(slot / atlas.cols) * c + c / 2);
    const cs = Math.cos(rot);
    const sn = Math.sin(rot);
    const side = rot + 1.5708;
    g.fillStyle = 'rgba(0,0,0,0.28)';
    g.beginPath();
    g.ellipse(0.9, 1.3, 2.9, 2.1, side, 0, TAU);
    g.fill();
    g.fillStyle = '#4a4636';
    g.beginPath();
    g.arc(-cs * 1.7, -sn * 1.7, 1.3, 0, TAU);
    g.fill();
    g.fillStyle = brigFill[brig];
    g.strokeStyle = brigDark[brig];
    g.lineWidth = 0.45;
    g.beginPath();
    g.ellipse(0, 0, 2.9, 1.75, side, 0, TAU);
    g.fill();
    g.stroke();
    if (gear === 2) {
      g.fillStyle = '#3d4750';
      g.beginPath();
      g.ellipse(0, 0, 1.7, 1.75, side, 0, TAU);
      g.fill();
    }
    if (gear === 3) {
      g.strokeStyle = '#f4ea9c';
      g.lineWidth = 0.75;
      g.beginPath();
      g.ellipse(0, 0, 3.1, 1.95, side, 0, TAU);
      g.stroke();
    }
    g.fillStyle = kind === 3 ? '#f4ea9c' : kind === 4 ? '#b7d68a' : hairs[kind];
    g.beginPath();
    g.arc(cs * 0.25, sn * 0.25, 1.45, 0, TAU);
    g.fill();
    if (gear > 0) {
      g.fillStyle = gear === 3 ? '#1e2a32' : '#f2f0e6';
      g.beginPath();
      g.arc(cs * 1.35, sn * 1.35, 0.75, 0, TAU);
      g.fill();
    }
  }

  const selfFigure = { id: 0, rx: 0, ry: 0, dx: 0, dy: 0, head: 0, rot: 0, mov: false, brig: 0, gear: 0, glow: 0, sick: false, hair: 0, self: true };

  const placed = [];

  function label(text, sx, sy, color, bold, force) {
    ctx.font = (bold ? '700 ' : '600 ') + '11px "Trebuchet MS", system-ui, sans-serif';
    const hw = ctx.measureText(text).width / 2 + 2;
    if (!force) {
      for (let i = 0; i < placed.length; i += 3) {
        if (Math.abs(placed[i] - sx) < placed[i + 2] + hw && Math.abs(placed[i + 1] - sy) < 12) return;
      }
    }
    placed.push(sx, sy, hw);
    ctx.textAlign = 'center';
    ctx.textBaseline = 'alphabetic';
    ctx.lineWidth = 3;
    ctx.strokeStyle = 'rgba(12,14,8,0.85)';
    ctx.strokeText(text, sx, sy);
    ctx.fillStyle = color;
    ctx.fillText(text, sx, sy);
  }

  const nameList = [];

  function drawOverlay(now, camX, camY) {
    const s = view.scale;
    const ox = view.w / 2 - camX * s;
    const oy = view.h / 2 - camY * s;

    nameList.length = 0;
    hovered = null;
    let hd = 36;
    const hx = input.mx >= 0 ? (input.mx - ox) / s : -1e9;
    const hy = input.mx >= 0 ? (input.my - oy) / s : -1e9;
    for (let i = 0; i < vis.length; i++) {
      const p = vis[i];
      if (p === selfFigure) continue;
      const dx = p.rx - me.x;
      const dy = p.ry - me.y;
      const d2 = dx * dx + dy * dy;
      if (d2 < 38 * 38) nameList.push([d2, p]);
      const mx = p.rx - hx;
      const my = p.ry - hy;
      const m2 = mx * mx + my * my;
      if (m2 < hd) {
        hd = m2;
        hovered = p;
      }
    }
    if (nameList.length > 14) {
      nameList.sort((a, b) => a[0] - b[0]);
      nameList.length = 14;
    }
    nameList.sort((a, b) => a[0] - b[0]);
    placed.length = 0;
    label(me.name, me.x * s + ox, me.y * s + oy - 6 * s, '#ffffff', true, true);
    for (let i = 0; i < nameList.length; i++) {
      const p = nameList[i][1];
      if (p === hovered || bubbles.has(p.id)) continue;
      const nm = names.get(p.id);
      if (nm) label(nm, p.rx * s + ox, p.ry * s + oy - 5.2 * s, 'rgba(236,227,200,0.86)', false, false);
    }
    if (hovered) {
      const nm = names.get(hovered.id) || 'Volunteer';
      const extra = gameLayer() ? ' · ' + D.brigades[hovered.brig].name + (hovered.gear ? ' · ' + D.gear[hovered.gear].short : '') + (hovered.sick ? ' · sick' : '') : '';
      label(nm + extra, hovered.rx * s + ox, hovered.ry * s + oy - 5.2 * s, D.brigades[hovered.brig].color, true, true);
    }

    for (let i = floaters.length - 1; i >= 0; i--) {
      const f = floaters[i];
      const a = (now - f.t0) / 1100;
      if (a >= 1) {
        floaters.splice(i, 1);
        continue;
      }
      ctx.globalAlpha = 1 - a * a;
      ctx.font = '700 ' + (f.big ? 17 : 13) + 'px "Courier New", monospace';
      ctx.textAlign = 'center';
      ctx.lineWidth = 3;
      ctx.strokeStyle = 'rgba(12,14,8,0.85)';
      const fx = f.x * s + ox + 16;
      const fy = f.y * s + oy - 10 - a * 34;
      ctx.strokeText(f.text, fx, fy);
      ctx.fillStyle = f.color;
      ctx.fillText(f.text, fx, fy);
      ctx.globalAlpha = 1;
    }

    let shown = 0;
    for (const [id, b] of bubbles) {
      if (now > b.until) {
        bubbles.delete(id);
        continue;
      }
      let px;
      let py;
      if (id === me.id) {
        px = me.x;
        py = me.y;
      } else {
        const p = players.get(id);
        if (!p) continue;
        px = p.rx;
        py = p.ry;
      }
      if (++shown > 10) break;
      const sx = px * s + ox;
      const sy = py * s + oy - 7 * s;
      ctx.font = '600 12px "Trebuchet MS", system-ui, sans-serif';
      let w = 0;
      for (const l of b.lines) w = Math.max(w, ctx.measureText(l).width);
      const bw = w + 14;
      const bh = b.lines.length * 15 + 8;
      const fade = clamp((b.until - now) / 400, 0, 1);
      ctx.globalAlpha = fade;
      ctx.fillStyle = '#ece3c8';
      ctx.strokeStyle = '#23261a';
      ctx.lineWidth = 1.2;
      ctx.beginPath();
      ctx.roundRect(sx - bw / 2, sy - bh - 6, bw, bh, 5);
      ctx.moveTo(sx - 5, sy - 6.5);
      ctx.lineTo(sx, sy);
      ctx.lineTo(sx + 5, sy - 6.5);
      ctx.fill();
      ctx.stroke();
      ctx.fillStyle = '#23261a';
      ctx.textAlign = 'center';
      ctx.textBaseline = 'alphabetic';
      b.lines.forEach((l, i) => ctx.fillText(l, sx, sy - bh + 10 + i * 15));
      ctx.globalAlpha = 1;
    }

    const c = compassSpot();
    if (c) {
      ctx.save();
      ctx.translate(c.x, c.y);
      ctx.rotate(c.a);
      const bob = Math.sin(now / 260) * 3;
      ctx.fillStyle = 'rgba(166,255,92,0.92)';
      ctx.strokeStyle = 'rgba(12,14,8,0.85)';
      ctx.lineWidth = 2;
      ctx.beginPath();
      ctx.moveTo(17 + bob, 0);
      ctx.lineTo(-7 + bob, -11);
      ctx.lineTo(-2 + bob, 0);
      ctx.lineTo(-7 + bob, 11);
      ctx.closePath();
      ctx.fill();
      ctx.stroke();
      ctx.restore();
      const lx = c.x - Math.cos(c.a) * 30;
      const ly = c.y - Math.sin(c.a) * 30 + 4;
      ctx.font = '700 12px "Courier New", monospace';
      ctx.textAlign = 'center';
      ctx.lineWidth = 3;
      ctx.strokeStyle = 'rgba(12,14,8,0.85)';
      const t = c.d > hot.r ? km(c.d - hot.r) : 'in the hot zone';
      ctx.strokeText(t, lx, ly);
      ctx.fillStyle = '#c8ff96';
      ctx.fillText(t, lx, ly);
    }

    if (view.fog) ctx.drawImage(view.fog, 0, 0, view.w, view.h);

    if (view.w > 900 && view.h > 560 && view.mini) {
      const mx = 10;
      const my = 112;
      const n = 150;
      ctx.globalAlpha = 0.9;
      ctx.drawImage(view.mini, mx, my);
      ctx.globalAlpha = 1;
      ctx.strokeStyle = 'rgba(232,224,196,0.35)';
      ctx.lineWidth = 1;
      ctx.strokeRect(mx + 0.5, my + 0.5, n - 1, n - 1);
      const k = n / R.world;
      if (hot.known) {
        const pr = 3 + ((now / 900) % 1) * 7;
        ctx.strokeStyle = 'rgba(166,255,92,' + (1 - (pr - 3) / 7).toFixed(2) + ')';
        ctx.lineWidth = 1.5;
        ctx.beginPath();
        ctx.arc(mx + hot.x * k, my + hot.y * k, pr, 0, TAU);
        ctx.stroke();
        ctx.fillStyle = '#a6ff5c';
        ctx.beginPath();
        ctx.arc(mx + hot.x * k, my + hot.y * k, 3, 0, TAU);
        ctx.fill();
      }
      ctx.fillStyle = '#ffffff';
      ctx.strokeStyle = '#14170f';
      ctx.lineWidth = 1.5;
      ctx.beginPath();
      ctx.arc(mx + me.x * k, my + me.y * k, 3, 0, TAU);
      ctx.fill();
      ctx.stroke();
      ctx.font = '700 10px "Courier New", monospace';
      ctx.textAlign = 'left';
      ctx.fillStyle = 'rgba(236,227,200,0.85)';
      ctx.fillText('Sector ' + World.sectorName(me.x, me.y), mx + 4, my + n - 5);
    }
  }

  function frame(now) {
    requestAnimationFrame(frame);
    const dt = Math.min(0.1, (now - (perf.last || now)) / 1000);
    perf.times[perf.n % 600] = now - (perf.last || now);
    perf.last = now;
    const t0 = performance.now();

    if (me.joined) {
      steer(now);
      if (input.useHeld) tryUse();
      const px = me.x;
      const py = me.y;
      me.x = clamp(me.x + move.dx * R.speed * dt, 0, R.world);
      me.y = clamp(me.y + move.dy * R.speed * dt, 0, R.world);
      if (move.cx || move.cy) {
        const k = 1 - Math.exp(-dt * 7);
        me.x += move.cx * k;
        me.y += move.cy * k;
        move.cx *= 1 - k;
        move.cy *= 1 - k;
      }
      me.moving = move.dx !== 0 || move.dy !== 0;
      if (me.moving) me.head = Math.atan2(move.dy, move.dx);
      else if (Math.abs(me.x - px) + Math.abs(me.y - py) < 0.001) me.moving = false;
    } else if (phase !== 'playing') {
      me.x = 3300 + Math.cos(now / 9000) * 500;
      me.y = 3300 + Math.sin(now / 9000) * 420;
    }

    const s = view.scale;
    const dpr = view.dpr;
    const camX = me.x;
    const camY = me.y;
    const hw = view.w / 2 / s;
    const hh = view.h / 2 / s;
    const x0 = camX - hw;
    const y0 = camY - hh;
    const x1 = camX + hw;
    const y1 = camY + hh;

    World.drawGround(ctx, camX, camY, s, dpr, view.w, view.h);
    ctx.setTransform(dpr * s, 0, 0, dpr * s, dpr * (view.w / 2 - camX * s), dpr * (view.h / 2 - camY * s));
    World.draw(ctx, x0, y0, x1, y1, 1 / s, now);

    if (hot.known && hot.x + hot.r > x0 && hot.x - hot.r < x1 && hot.y + hot.r > y0 && hot.y - hot.r < y1) drawMutant(now, 1 / s);

    if (me.joined) {
      if (input.dest) {
        ctx.strokeStyle = 'rgba(255,255,255,0.55)';
        ctx.lineWidth = 0.6;
        const rr = 2.2 + Math.sin(now / 160) * 0.5;
        ctx.beginPath();
        ctx.arc(input.dest.x, input.dest.y, rr, 0, TAU);
        ctx.moveTo(input.dest.x - 4, input.dest.y);
        ctx.lineTo(input.dest.x + 4, input.dest.y);
        ctx.moveTo(input.dest.x, input.dest.y - 4);
        ctx.lineTo(input.dest.x, input.dest.y + 4);
        ctx.stroke();
      }
      const up = (now - use.pulse) / 450;
      if (up >= 0 && up < 1) {
        ctx.strokeStyle = 'rgba(255,240,200,' + (0.8 * (1 - up)).toFixed(3) + ')';
        ctx.lineWidth = 0.8;
        ctx.beginPath();
        ctx.arc(me.x, me.y, 4 + up * 9, 0, TAU);
        ctx.stroke();
      }
      drawPlayers(now, x0, y0, x1, y1);
    } else {
      vis.length = 0;
    }

    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    if (me.joined) drawOverlay(now, camX, camY);
    else if (view.fog) ctx.drawImage(view.fog, 0, 0, view.w, view.h);

    if (me.joined) {
      const cool = clamp((now - use.last) / R.useMs, 0, 1);
      const off = (182.2 * (1 - cool)).toFixed(1);
      if (el.usering.dataset.o !== off) {
        el.usering.dataset.o = off;
        el.usering.style.strokeDashoffset = cool >= 1 ? '182.2' : off;
        el.usebtn.classList.toggle('wait', cool < 1);
      }
      const tickNow = net.tick + (now - net.tickAt) / R.tickMs;
      const left = Math.max(0, Math.ceil((R.period - (tickNow % R.period)) / 20));
      const txt = Math.floor(left / 60) + ':' + String(left % 60).padStart(2, '0');
      if (txt !== lastClock) {
        lastClock = txt;
        el.clock.textContent = txt;
        el.clock.classList.toggle('soon', left <= 10);
      }
      let rate = 0.4 + prof.dose / R.doseMax * 2.5;
      if (doseGain > 0) rate += doseGain / D.gear[0].rate * 30;
      else if (hot.known) {
        const d = Math.hypot(hot.x - me.x, hot.y - me.y);
        if (d < 800) rate += (1 - (d - hot.r) / 600) * 5;
      }
      Sound.geiger(rate);
      if (now - lastSweep > 1000) {
        lastSweep = now;
        for (const [id, p] of players) {
          if (now - p.last > 3000) {
            players.delete(id);
            names.delete(id);
          }
        }
      }
    }

    perf.draws[perf.n % 600] = performance.now() - t0;
    perf.n++;
  }

  function bind() {
    window.addEventListener('resize', resize);
    window.addEventListener('orientationchange', resize);

    $('joinform').addEventListener('submit', (e) => {
      e.preventDefault();
      if (phase === 'connecting') return;
      Sound.init();
      connect(cleanName(el.nameinput.value));
      el.nameinput.blur();
    });
    $('reconnect').addEventListener('click', () => {
      Sound.init();
      el.lost.hidden = true;
      el.join.hidden = false;
      el.hud.hidden = true;
      connect(cleanName(me.name || wantName));
    });

    window.addEventListener('keydown', (e) => {
      const typing = document.activeElement === el.chatin || document.activeElement === el.nameinput;
      if (e.code === 'Escape') {
        el.book.hidden = true;
        el.canteen.hidden = true;
        el.board.hidden = true;
        if (typing) document.activeElement.blur();
        document.body.classList.remove('chatting');
        return;
      }
      if (typing || !me.joined) return;
      if (e.ctrlKey || e.metaKey || e.altKey) return;
      switch (e.code) {
        case 'KeyW': case 'KeyA': case 'KeyS': case 'KeyD':
        case 'ArrowUp': case 'ArrowDown': case 'ArrowLeft': case 'ArrowRight':
          input.keys.add(e.code);
          e.preventDefault();
          break;
        case 'Space':
          input.useHeld = true;
          tryUse();
          e.preventDefault();
          break;
        case 'Enter':
          openChat();
          e.preventDefault();
          break;
        case 'KeyB': if (!e.repeat) togglePanel('book'); break;
        case 'KeyC': if (!e.repeat) togglePanel('canteen'); break;
        case 'KeyG': if (!e.repeat) goMutant(); break;
        case 'KeyM': if (!e.repeat) toggleSound(); break;
        case 'KeyT': if (!e.repeat && prof.sick) cure_(); break;
        default: break;
      }
    });
    window.addEventListener('keyup', (e) => {
      input.keys.delete(e.code);
      if (e.code === 'Space') input.useHeld = false;
    });
    window.addEventListener('blur', () => {
      input.keys.clear();
      input.useHeld = false;
      input.held = false;
    });

    canvas.addEventListener('pointerdown', (e) => {
      if (!me.joined) return;
      if (document.activeElement === el.chatin) el.chatin.blur();
      document.body.classList.remove('chatting');
      if (e.pointerType === 'touch') document.body.classList.add('touch');
      const c = compassSpot();
      if (c && Math.hypot(e.clientX - c.x, e.clientY - c.y) < 40) {
        goMutant();
        return;
      }
      input.held = true;
      input.dest = screenToWorld(e.clientX, e.clientY);
      try {
        canvas.setPointerCapture(e.pointerId);
      } catch (err) {}
    });
    canvas.addEventListener('pointermove', (e) => {
      if (e.pointerType === 'mouse') {
        input.mx = e.clientX;
        input.my = e.clientY;
      }
      if (input.held && me.joined) input.dest = screenToWorld(e.clientX, e.clientY);
    });
    const release = () => {
      input.held = false;
    };
    canvas.addEventListener('pointerup', release);
    canvas.addEventListener('pointercancel', release);
    canvas.addEventListener('pointerleave', () => {
      input.mx = -1;
    });
    canvas.addEventListener('contextmenu', (e) => e.preventDefault());

    const stickMove = (e) => {
      const r = el.stick.getBoundingClientRect();
      const half = r.width / 2;
      let x = (e.clientX - r.left - half) / (half * 0.72);
      let y = (e.clientY - r.top - half) / (half * 0.72);
      const l = Math.hypot(x, y);
      if (l > 1) {
        x /= l;
        y /= l;
      }
      input.sx = x;
      input.sy = y;
      el.knob.style.transform = 'translate(' + (x * half * 0.6).toFixed(1) + 'px,' + (y * half * 0.6).toFixed(1) + 'px)';
    };
    el.stick.addEventListener('pointerdown', (e) => {
      input.stick = true;
      try {
        el.stick.setPointerCapture(e.pointerId);
      } catch (err) {}
      stickMove(e);
      e.preventDefault();
    });
    el.stick.addEventListener('pointermove', (e) => {
      if (input.stick) stickMove(e);
    });
    const stickEnd = () => {
      input.stick = false;
      input.sx = 0;
      input.sy = 0;
      el.knob.style.transform = '';
    };
    el.stick.addEventListener('pointerup', stickEnd);
    el.stick.addEventListener('pointercancel', stickEnd);

    el.usebtn.addEventListener('pointerdown', (e) => {
      input.useHeld = true;
      tryUse();
      e.preventDefault();
    });
    const useEnd = () => {
      input.useHeld = false;
    };
    el.usebtn.addEventListener('pointerup', useEnd);
    el.usebtn.addEventListener('pointercancel', useEnd);
    el.usebtn.addEventListener('pointerleave', useEnd);
    el.usebtn.addEventListener('contextmenu', (e) => e.preventDefault());

    $('bookbtn').addEventListener('click', () => togglePanel('book'));
    $('shopbtn').addEventListener('click', () => togglePanel('canteen'));
    $('gobtn').addEventListener('click', goMutant);
    $('chatbtn').addEventListener('click', openChat);
    $('curebtn').addEventListener('click', cure_);
    el.soundbtn.addEventListener('click', toggleSound);
    for (const b of document.querySelectorAll('[data-close]')) {
      b.addEventListener('click', () => {
        $(b.dataset.close).hidden = true;
      });
    }
    for (const p of [el.book, el.canteen]) {
      p.addEventListener('pointerdown', (e) => {
        if (e.target === p) p.hidden = true;
      });
    }

    $('chatform').addEventListener('submit', (e) => {
      e.preventDefault();
      if (sendChat(el.chatin.value)) {
        el.chatin.value = '';
        el.chatin.blur();
        document.body.classList.remove('chatting');
      }
    });
    el.chatin.addEventListener('blur', () => {
      setTimeout(() => {
        if (document.activeElement !== el.chatin) document.body.classList.remove('chatting');
      }, 150);
    });
  }

  function openChat() {
    document.body.classList.add('chatting');
    el.chatin.focus();
  }

  function toggleSound() {
    Sound.init();
    Sound.setMuted(!Sound.isMuted());
    el.soundbtn.textContent = Sound.isMuted() ? 'Sound off' : 'Sound on';
  }

  function boot() {
    if (window.matchMedia && window.matchMedia('(pointer: coarse)').matches) document.body.classList.add('touch');
    try {
      const saved = localStorage.getItem('subota.name');
      if (saved) el.nameinput.value = cleanName(saved);
    } catch (e) {}
    resize();
    bind();
    requestAnimationFrame(frame);
  }

  window.Subota.debug = {
    inject(bytes) {
      feedLocal(bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes));
    },
    state() {
      return {
        phase, id: me.id, name: me.name, x: me.x, y: me.y, sx: me.sx, sy: me.sy, flags: me.flags,
        tick: net.tick, frames: net.frames, ext: net.ext, players: players.size, visible: vis.length,
        hot: hot.known ? { x: hot.x, y: hot.y, r: hot.r } : null,
        payout: hot.known ? D.yieldAt(me.sx - hot.x, me.sy - hot.y).pay : null, keep: hot.known ? D.yieldAt(me.sx - hot.x, me.sy - hot.y).keep : null,
        zone: hot.known ? D.yieldAt(me.sx - hot.x, me.sy - hot.y).inside : null,
        wallet: prof.wallet, lifetime: prof.lifetime, book: prof.book, dose: prof.dose, gear: prof.gear,
        brigade: myBrigade(), sick: prof.sick, lead: move.lead, moveSeq: move.seq, useSeq: use.seq
      };
    },
    frames() {
      const n = Math.min(perf.n, 600);
      const a = Array.from(perf.times.slice(0, n)).sort((p, q) => p - q);
      const d = Array.from(perf.draws.slice(0, n)).sort((p, q) => p - q);
      const avg = (l) => l.reduce((s, v) => s + v, 0) / Math.max(1, l.length);
      return {
        n, frameAvg: avg(a), frameP95: a[Math.floor(n * 0.95)] || 0, frameMax: a[n - 1] || 0,
        drawAvg: avg(d), drawP95: d[Math.floor(n * 0.95)] || 0, drawMax: d[n - 1] || 0
      };
    }
  };

  boot();
})();
