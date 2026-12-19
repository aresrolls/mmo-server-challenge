(function () {
  'use strict';

  let ctx = null;
  let master = null;
  let click = null;
  let muted = false;
  let nextClick = 0;

  function init() {
    if (ctx) {
      if (ctx.state === 'suspended') ctx.resume();
      return;
    }
    const AC = window.AudioContext || window.webkitAudioContext;
    if (!AC) return;
    try {
      ctx = new AC();
    } catch (e) {
      ctx = null;
      return;
    }
    master = ctx.createGain();
    master.gain.value = muted ? 0 : 0.5;
    master.connect(ctx.destination);
    const n = Math.floor(ctx.sampleRate * 0.012);
    click = ctx.createBuffer(1, n, ctx.sampleRate);
    const d = click.getChannelData(0);
    for (let i = 0; i < n; i++) {
      const e = Math.exp(-i / (n * 0.12));
      d[i] = (Math.random() * 2 - 1) * e * (i < 3 ? 1 : 0.6);
    }
    nextClick = ctx.currentTime + 0.2;
  }

  function setMuted(m) {
    muted = m;
    if (master) master.gain.value = m ? 0 : 0.5;
  }

  function isMuted() {
    return muted;
  }

  function geiger(rate) {
    if (!ctx || muted || ctx.state !== 'running') return;
    const now = ctx.currentTime;
    if (nextClick < now - 0.5) nextClick = now;
    const horizon = now + 0.12;
    let guard = 0;
    while (nextClick < horizon && guard < 24) {
      guard++;
      if (nextClick >= now) {
        const src = ctx.createBufferSource();
        src.buffer = click;
        src.playbackRate.value = 0.85 + Math.random() * 0.5;
        const g = ctx.createGain();
        g.gain.value = 0.25 + Math.random() * 0.3;
        const f = ctx.createBiquadFilter();
        f.type = 'bandpass';
        f.frequency.value = 2600 + Math.random() * 1400;
        f.Q.value = 1.2;
        src.connect(f);
        f.connect(g);
        g.connect(master);
        src.start(nextClick);
      }
      nextClick += -Math.log(1 - Math.random()) / Math.max(0.05, rate);
    }
  }

  function tone(type, freq, at, dur, vol, slide) {
    const o = ctx.createOscillator();
    const g = ctx.createGain();
    o.type = type;
    o.frequency.setValueAtTime(freq, at);
    if (slide) o.frequency.exponentialRampToValueAtTime(slide, at + dur);
    g.gain.setValueAtTime(0.0001, at);
    g.gain.exponentialRampToValueAtTime(vol, at + 0.012);
    g.gain.exponentialRampToValueAtTime(0.0001, at + dur);
    o.connect(g);
    g.connect(master);
    o.start(at);
    o.stop(at + dur + 0.02);
  }

  function hiss(at, dur, vol) {
    const n = Math.floor(ctx.sampleRate * dur);
    const b = ctx.createBuffer(1, n, ctx.sampleRate);
    const d = b.getChannelData(0);
    for (let i = 0; i < n; i++) d[i] = (Math.random() * 2 - 1) * (1 - i / n);
    const s = ctx.createBufferSource();
    s.buffer = b;
    const f = ctx.createBiquadFilter();
    f.type = 'highpass';
    f.frequency.value = 1800;
    const g = ctx.createGain();
    g.gain.value = vol;
    s.connect(f);
    f.connect(g);
    g.connect(master);
    s.start(at);
  }

  function blip() {
    if (!ctx || muted) return;
    const t = ctx.currentTime + 0.01;
    hiss(t, 0.22, 0.12);
    tone('square', 880, t, 0.07, 0.08);
    tone('square', 660, t + 0.09, 0.09, 0.08);
  }

  function chime(tier) {
    if (!ctx || muted) return;
    const t = ctx.currentTime + 0.01;
    const scale = [523.25, 659.25, 783.99, 1046.5, 1318.5, 1568, 2093];
    const notes = tier + 1;
    const vol = 0.07 + tier * 0.02;
    for (let i = 0; i < notes; i++) {
      tone('triangle', scale[Math.min(scale.length - 1, i + (tier > 2 ? 1 : 0))], t + i * 0.085, 0.22 + tier * 0.06, vol);
    }
    if (tier >= 4) {
      tone('sine', 261.6, t, 1.1, 0.12);
      tone('sine', 392, t + 0.3, 1.0, 0.1);
    }
  }

  function deny() {
    if (!ctx || muted) return;
    const t = ctx.currentTime + 0.01;
    tone('sawtooth', 180, t, 0.16, 0.06, 110);
  }

  function siren() {
    if (!ctx || muted) return;
    const t = ctx.currentTime + 0.01;
    tone('sine', 420, t, 0.5, 0.07, 640);
    tone('sine', 640, t + 0.5, 0.5, 0.07, 420);
  }

  window.Subota = window.Subota || {};
  window.Subota.audio = { init, setMuted, isMuted, geiger, blip, chime, deny, siren };
})();
