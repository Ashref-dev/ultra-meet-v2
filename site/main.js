// Ultra Transcribe site. The recorder and meeting window are simulations: no audio, no microphone, no permissions.
(() => {
  "use strict";

  const C = window.ULTRA;
  const $ = (s, r = document) => r.querySelector(s);
  const $$ = (s, r = document) => Array.from(r.querySelectorAll(s));
  const reduce = matchMedia("(prefers-reduced-motion: reduce)");
  const desktop = matchMedia("(min-width: 960px)");
  const clamp = (v, lo, hi) => Math.min(hi, Math.max(lo, v));
  const pad = (n) => String(n).padStart(2, "0");
  const stamp = (s) => `${pad(Math.floor(s / 60))}:${pad(Math.floor(s % 60))}`;
  const pick = (path) => path.split(".").reduce((o, k) => (o ? o[k] : undefined), C);

  // Colors shared with the CSS tokens.
  const COLORS = {
    you: [26, 143, 92], youDeep: [8, 87, 54],
    col: [232, 115, 18], colDeep: [179, 38, 23],
    ink: [217, 64, 20], off: [111, 102, 93],
  };
  const mix = (a, b, t) => [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t];
  const rgba = (c, a) => `rgba(${c[0] | 0},${c[1] | 0},${c[2] | 0},${a.toFixed(3)})`;

  function seeded(seed) {
    let t = seed >>> 0;
    return () => {
      t += 0x6d2b79f5;
      let r = Math.imul(t ^ (t >>> 15), 1 | t);
      r ^= r + Math.imul(r ^ (r >>> 7), 61 | r);
      return ((r ^ (r >>> 14)) >>> 0) / 4294967296;
    };
  }
  function fitCanvas(canvas, w, h, dprCap = 2) {
    const dpr = Math.min(dprCap, window.devicePixelRatio || 1);
    canvas.width = Math.max(1, Math.round(w * dpr));
    canvas.height = Math.max(1, Math.round(h * dpr));
    const ctx = canvas.getContext("2d");
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    return ctx;
  }
  const dot = (ctx, x, y, r, fill) => { ctx.fillStyle = fill; ctx.beginPath(); ctx.arc(x, y, r, 0, Math.PI * 2); ctx.fill(); };

  // A pristine copy of the recreated app, taken before any script touches it, for the small-screen frames.
  const scene = $("[data-scene]");
  const pristine = scene.cloneNode(true);
  pristine.removeAttribute("data-scene");

  $$("[data-href]").forEach((a) => { const v = pick(a.dataset.href); if (v) a.href = v; });

  // ---------- Dot fields: the app's DotMatrix (Components.swift) on canvas ----------
  // A column's reach is pow(level, 1.4) of the half height; lit dots run deep at the center line to light at the
  // edges; unlit dots stay as the lattice. Levels below 0.12 light nothing, as in the app.
  const RATE = 9; // columns per second, which is also the tape's samples per second
  const SHADES = 8;
  const TURNS = [
    { who: "you", lang: "EN", text: "Thanks for joining. Let’s settle the launch date." },
    { who: "col", lang: "EN", text: "Design is ready. QA needs two more days." },
    { who: "col", lang: "AR", text: "إذن ننقل الإطلاق إلى يوم الإثنين؟", rtl: true },
    { who: "you", lang: "EN", text: "Monday works. I’ll tell support today." },
    { who: "col", lang: "FR", text: "Je prépare les notes de version pour vendredi." },
  ];

  // A looping conversation: timed turns and one level per column, with natural pauses between turns.
  function conversation(turns, seed) {
    const rand = seeded(seed);
    let t = 0.4;
    const timed = turns.map((turn) => {
      const words = turn.text.split(/\s+/);
      const duration = Math.max(1.9, words.length * 0.38);
      const timedTurn = { ...turn, words, start: t, end: t + duration };
      t += duration + 0.8 + rand() * 0.5;
      return timedTurn;
    });
    const length = Math.ceil(t * RATE);
    const level = new Float32Array(length);
    const who = new Uint8Array(length);
    for (let i = 0; i < length; i++) {
      const s = i / RATE;
      const turn = timed.find((x) => s >= x.start && s <= x.end);
      if (!turn) { level[i] = 0.02 + rand() * 0.05; continue; }
      const p = (s - turn.start) / (turn.end - turn.start);
      const w = p * turn.words.length;
      // Speech is uneven from one sample to the next: syllable bursts, short dips between words, and jitter.
      const env = Math.pow(Math.sin(Math.PI * p), 0.6);
      const syllable = Math.pow(Math.abs(Math.sin(Math.PI * w * 2.3 + turn.start * 3)), 0.8);
      const between = w % 1 > 0.84 ? 0.35 : 1;
      level[i] = clamp(env * (0.22 + 0.78 * syllable) * between * (0.55 + 0.45 * rand()) + rand() * 0.05, 0, 1);
      who[i] = turn.who === "col" ? 1 : 0;
    }
    return { turns: timed, level, who, length, seconds: length / RATE };
  }

  const SPEAKERS = [[COLORS.youDeep, COLORS.you], [COLORS.colDeep, COLORS.col]];
  const shadeFills = SPEAKERS.map(([deep, light]) => Array.from({ length: SHADES }, (_, q) => rgba(mix(deep, light, q / (SHADES - 1)), 1)));
  const inkFills = Array.from({ length: 6 }, (_, i) => rgba(COLORS.ink, (i + 1) / 6 * 0.8));

  class DotField {
    constructor(canvas, talk, options = {}) {
      this.canvas = canvas;
      this.talk = talk;
      this.o = options;
      this.pos = options.pos ?? 0;
      this.reveal = options.reveal ?? 1;
      this.kick = 0;
      this.halo = 0;
      this.amp = 1; // eases to 0 when the instrument stops, leaving the lattice
      this.pointer = null;
      this.ripples = [];
      this.lattice = document.createElement("canvas");
      this.lit = new Float32Array(0);
    }
    // Reads pitch, dot size and lattice strength from CSS, sizes the canvas at device resolution, and caches the lattice.
    measure() {
      const style = getComputedStyle(this.canvas);
      this.pitch = parseFloat(style.getPropertyValue("--pitch")) || 9;
      this.r = (parseFloat(style.getPropertyValue("--dot")) || 4) / 2;
      const unlit = parseFloat(style.getPropertyValue("--unlit")) || 0.16;
      this.w = this.canvas.clientWidth;
      this.h = this.canvas.clientHeight;
      this.ctx = fitCanvas(this.canvas, this.w, this.h, 2);
      this.cols = Math.ceil(this.w / this.pitch);
      this.rows = Math.max(1, Math.floor(this.h / this.pitch));
      this.yInset = (this.h - this.rows * this.pitch) / 2;
      this.lit = new Float32Array(this.cols);
      this.band = [0, this.rows - 1];
      if (this.o.layout) this.o.layout(this);
      else { this.center = (this.rows - 1) / 2; this.reachMax = this.center + 0.6; }
      const ctx = fitCanvas(this.lattice, this.w, this.h, 2);
      const path = new Path2D();
      for (let c = 0; c < this.cols; c++) {
        if (this.skip(c)) continue;
        const x = c * this.pitch + this.pitch / 2;
        for (let row = this.band[0]; row <= this.band[1]; row++) {
          const y = this.yInset + row * this.pitch + this.pitch / 2;
          path.moveTo(x + this.r, y);
          path.arc(x, y, this.r, 0, Math.PI * 2);
        }
      }
      ctx.fillStyle = rgba(COLORS.off, unlit);
      ctx.fill(path);
    }
    skip(c) {
      return this.calm ? c * this.pitch + this.pitch > this.calm[0] && c * this.pitch < this.calm[1] : false;
    }
    sample(pos) {
      const { level, who, length } = this.talk;
      const i = Math.floor(pos);
      const f = pos - i;
      const a = level[((i % length) + length) % length];
      const b = level[(((i + 1) % length) + length) % length];
      return [a + (b - a) * f, who[((Math.round(pos) % length) + length) % length]];
    }
    // Tape time, in seconds, of the newest column at the right edge.
    now() {
      return ((((this.pos + this.cols) % this.talk.length) + this.talk.length) % this.talk.length) / RATE;
    }
    draw() {
      const { ctx, w, h, pitch, r, cols, rows, center } = this;
      if (!ctx) return;
      ctx.clearRect(0, 0, w, h);
      ctx.drawImage(this.lattice, 0, 0, w, h);
      const paths = [[], []];
      const gain = 1 + 0.4 * this.kick;
      const edgeCol = this.reveal * cols;
      for (let c = 0; c < cols; c++) {
        this.lit[c] = -1;
        if (c > edgeCol || this.skip(c)) continue;
        const [raw, who] = this.sample(this.pos + c);
        const level = raw * this.amp;
        if (level <= 0.12) continue;
        const reach = Math.min(this.reachMax, Math.pow(level, 1.4) * this.reachMax * gain);
        this.lit[c] = reach;
        const x = c * pitch + pitch / 2;
        const from = Math.max(0, Math.ceil(center - reach));
        const to = Math.min(rows - 1, Math.floor(center + reach));
        for (let row = from; row <= to; row++) {
          const distance = Math.abs(row - center);
          const q = Math.round(Math.min(1, distance / Math.max(1, reach + 0.5)) * (SHADES - 1));
          const list = paths[who];
          const path = list[q] || (list[q] = new Path2D());
          const y = this.yInset + row * pitch + pitch / 2;
          path.moveTo(x + r, y);
          path.arc(x, y, r, 0, Math.PI * 2);
        }
      }
      paths.forEach((list, who) => list.forEach((path, q) => { if (path) { ctx.fillStyle = shadeFills[who][q]; ctx.fill(path); } }));
      if (this.halo > 0.02 || this.ripples.length) this.drawLight();
    }
    // Every lit dot of the last frame, in canvas coordinates, with its fill: the morph's starting points.
    litDots() {
      const out = [];
      const { pitch, rows, center } = this;
      for (let c = 0; c < this.cols; c++) {
        const reach = this.lit[c];
        if (!(reach >= 0)) continue;
        const who = this.sample(this.pos + c)[1];
        const from = Math.max(0, Math.ceil(center - reach));
        const to = Math.min(rows - 1, Math.floor(center + reach));
        for (let row = from; row <= to; row++) {
          const q = Math.round(Math.min(1, Math.abs(row - center) / Math.max(1, reach + 0.5)) * (SHADES - 1));
          out.push({ x: c * pitch + pitch / 2, y: this.yInset + row * pitch + pitch / 2, fill: shadeFills[who][q] });
        }
      }
      return out;
    }
    // The pointer's soft halo and a tap's ripple: unlit dots take on the ink color for a moment.
    drawLight() {
      const { ctx, pitch, r, cols, rows, center } = this;
      const buckets = [];
      const add = (x, y, alpha) => {
        const i = Math.min(5, Math.floor(alpha * 6));
        if (i < 0 || alpha < 0.05) return;
        const path = buckets[i] || (buckets[i] = new Path2D());
        path.moveTo(x + r, y);
        path.arc(x, y, r, 0, Math.PI * 2);
      };
      const R = 96;
      const reachOf = (c) => this.lit[c];
      const visit = (cx, cy, radius, fn) => {
        const c0 = Math.max(0, Math.floor((cx - radius) / pitch));
        const c1 = Math.min(cols - 1, Math.ceil((cx + radius) / pitch));
        const r0 = Math.max(0, Math.floor((cy - this.yInset - radius) / pitch));
        const r1 = Math.min(rows - 1, Math.ceil((cy - this.yInset + radius) / pitch));
        for (let c = c0; c <= c1; c++) {
          if (this.skip(c)) continue;
          const x = c * pitch + pitch / 2;
          for (let row = r0; row <= r1; row++) {
            if (Math.abs(row - center) <= reachOf(c)) continue;
            const y = this.yInset + row * pitch + pitch / 2;
            fn(x, y, Math.hypot(x - cx, y - cy));
          }
        }
      };
      if (this.pointer && this.halo > 0.02) {
        visit(this.pointer.x, this.pointer.y, R, (x, y, d) => {
          const f = Math.max(0, 1 - d / R);
          add(x, y, f * f * this.halo);
        });
      }
      for (const ripple of this.ripples) {
        const p = ripple.p;
        const radius = (1 - Math.pow(1 - p, 3)) * 260;
        visit(ripple.x, ripple.y, radius + pitch * 2, (x, y, d) => {
          const band = 1 - Math.abs(d - radius) / (pitch * 1.6);
          if (band > 0) add(x, y, band * (1 - p) * 0.95);
        });
      }
      buckets.forEach((path, i) => { if (path) { ctx.fillStyle = inkFills[i]; ctx.fill(path); } });
    }
  }

  // Runs fields while they are on screen and the tab is visible, in one requestAnimationFrame loop.
  const fields = new Set();
  let loopId = 0;
  let last = 0;
  function tick(now) {
    const dt = Math.min(0.1, (now - last) / 1000);
    fields.forEach((f) => { if (f.running) f.step(dt, now); });
    last = now;
    loopId = [...fields].some((f) => f.running) ? requestAnimationFrame(tick) : 0;
  }
  // Anything with { running, step(dt, now) } can join the one loop: dot fields, the recreated app, the morph.
  function wake() { if (!loopId) { last = performance.now(); loopId = requestAnimationFrame(tick); } }

  function runField(field, host, step) {
    field.running = false;
    field.drawnAt = 0;
    // Draws at about 30 frames a second; pointer light and ripples run at full rate.
    field.step = (dt, now) => {
      const active = step(dt, now);
      if (field.frozen && !active) return false;
      if (active || now - field.drawnAt > 31) { field.draw(); field.drawnAt = now; }
      return active;
    };
    const update = () => {
      field.running = field.visible && !document.hidden && !reduce.matches;
      if (field.running) wake();
    };
    new IntersectionObserver((e) => { field.visible = e[0].isIntersecting; update(); }).observe(host);
    document.addEventListener("visibilitychange", update);
    reduce.addEventListener("change", () => { update(); field.draw(); });
    fields.add(field);
    return update;
  }

  // ---------- Hero instrument: the waveform speaks in turns, and each turn is written out under it ----------
  // EN, AR and FR replay a sentence in that language.
  let hero = null;
  const LANG_TURN = { EN: 0, AR: 2, FR: 4 };
  function startInstrument() {
    const root = $("[data-instrument]");
    if (!root) return;
    const canvas = $("[data-inst-canvas]", root);
    const fieldEl = $("[data-inst-field]", root);
    const talk = conversation(TURNS, 11);
    const field = new DotField(canvas, talk, { reveal: reduce.matches ? 1 : 0 });
    const time = $("[data-inst-time]", root);
    const who = { you: $('[data-inst-who="you"]', root), col: $('[data-inst-who="col"]', root) };
    const captionBox = $("[data-inst-caption]", root);
    const chips = $$("[data-lang]", root);
    let elapsed = 0;
    let shownTurn = -1;
    let shownWords = -1;
    let caption = null;
    let speaker = "";
    let stopped = false;

    function makeCaption(turn) {
      const box = document.createElement("div");
      box.className = `cap ${turn.who}`;
      const meta = document.createElement("div");
      meta.className = "cap-meta";
      const dotEl = document.createElement("i");
      const name = document.createElement("span");
      name.className = "cap-who";
      name.dataset.t = turn.who === "you" ? "You" : "Colleagues";
      meta.append(dotEl, name);
      const text = document.createElement("p");
      text.className = "cap-text";
      if (turn.rtl) { text.dir = "rtl"; text.lang = "ar"; }
      turn.words.forEach((word, i) => {
        const span = document.createElement("span");
        span.className = "w";
        span.dataset.t = word;
        text.append(span, i < turn.words.length - 1 ? " " : "");
      });
      box.append(meta, text);
      return box;
    }
    // Which turn is on the tape at time t, and how many of its words have been heard.
    function locate(t) {
      const turns = talk.turns;
      let index = turns.length - 1;
      for (let i = 0; i < turns.length; i++) if (t >= turns[i].start) index = i;
      const turn = turns[index];
      const words = t < turn.start ? turn.words.length : clamp(Math.floor(((t - turn.start) / (turn.end - turn.start)) * turn.words.length + 0.4), 0, turn.words.length);
      return { index, turn, words, speaking: t >= turn.start && t <= turn.end };
    }
    function setSpeaker(now) {
      if (now === speaker) return;
      who.you?.classList.toggle("on", now === "you");
      who.col?.classList.toggle("on", now === "col");
      speaker = now;
    }
    function showCaption(t) {
      const { index, turn, words, speaking } = locate(t);
      if (index !== shownTurn) {
        if (caption) {
          const old = caption;
          old.classList.add("out");
          setTimeout(() => old.remove(), 600);
        }
        caption = makeCaption(turn);
        captionBox.append(caption);
        shownTurn = index;
        shownWords = 0;
        chips.forEach((c) => c.setAttribute("aria-pressed", String(c.dataset.lang === turn.lang)));
      }
      if (words !== shownWords) {
        $$(".w", caption).forEach((w, i) => w.classList.toggle("on", i < words));
        shownWords = words;
      }
      setSpeaker(speaking ? turn.who : "");
    }

    // Reduced motion: one composed frame, the chosen sentence complete.
    function still(index = 0) {
      const turn = talk.turns[index];
      field.reveal = 1;
      field.amp = stopped ? 0 : 1;
      field.pos = (turn.end + 0.3) * RATE - field.cols;
      field.draw();
      shownTurn = -1;
      showCaption(turn.end + 0.3);
      setSpeaker(stopped ? "" : turn.who);
      if (!elapsed) time.textContent = "00:04";
    }

    field.measure();
    // Starts with the tape just before the first sentence, so the field already holds the end of the last turn.
    field.pos = (talk.turns[0].start - 0.2) * RATE - field.cols;
    let revealAt = 0;
    const update = runField(field, fieldEl, (dt, now) => {
      const target = stopped ? 0 : 1;
      field.amp += (target - field.amp) * (1 - Math.exp(-dt / 0.2));
      if (Math.abs(target - field.amp) < 0.003) field.amp = target;
      if (field.amp > 0) field.pos += dt * RATE;
      if (field.reveal < 1) {
        revealAt = revealAt || now;
        const p = Math.min(1, (now - revealAt) / 1400);
        field.reveal = 1 - Math.pow(1 - p, 4);
      }
      const halo = field.pointer ? 1 : 0;
      field.halo += (halo - field.halo) * (1 - Math.exp(-dt / 0.16));
      field.kick *= Math.exp(-dt / 0.35);
      field.ripples.forEach((r) => { r.p += dt / 1.1; });
      field.ripples = field.ripples.filter((r) => r.p < 1);
      if (!stopped) {
        elapsed += dt;
        showCaption(field.now());
        const shown = stamp(elapsed);
        if (time.textContent !== shown) time.textContent = shown;
      }
      const lively = field.halo > 0.02 || field.ripples.length > 0 || field.kick > 0.02;
      field.frozen = stopped && field.amp === 0 && !lively;
      return lively || field.amp !== target;
    });

    function playLang(lang) {
      const index = LANG_TURN[lang];
      if (index === undefined) return;
      if (reduce.matches) { still(index); return; }
      const turn = talk.turns[index];
      field.pos = (turn.start + 0.05) * RATE - field.cols;
      field.reveal = 1;
      shownTurn = -1;
      field.kick = 0.5;
      showCaption(field.now());
      wake();
    }

    const local = (e) => { const b = canvas.getBoundingClientRect(); return { x: e.clientX - b.left, y: e.clientY - b.top }; };
    fieldEl.addEventListener("pointermove", (e) => { if (e.pointerType === "mouse") { field.pointer = local(e); wake(); } });
    fieldEl.addEventListener("pointerleave", () => { field.pointer = null; });
    fieldEl.addEventListener("pointerdown", (e) => {
      if (reduce.matches) return;
      field.ripples.push({ ...local(e), p: 0 });
      field.kick = 1;
      field.frozen = false;
      wake();
    });
    chips.forEach((c) => c.addEventListener("click", () => playLang(c.dataset.lang)));
    new ResizeObserver(() => { field.measure(); if (reduce.matches) still(Math.max(0, shownTurn)); else field.draw(); }).observe(canvas);

    if (reduce.matches) still();
    else showCaption(field.now());
    root.classList.add("is-on");
    update();
    reduce.addEventListener("change", () => { if (reduce.matches) still(Math.max(0, shownTurn)); });
    hero = { field, fieldEl, stopped: false };
  }

  // ---------- Download bookend: the same matrix, kept 48 px away from every word and button ----------
  function startBookend() {
    const canvas = $("canvas[data-atmo]");
    if (!canvas) return;
    const host = canvas.parentElement;
    const talk = conversation([TURNS[3], TURNS[1], TURNS[0], TURNS[4], TURNS[2]], 23);
    const field = new DotField(canvas, talk, {
      pos: 40,
      layout(f) {
        const parts = $$(".cta-icon, .h2, .cta-copy, .cta-actions, .cta-meta", host);
        const left = Math.min(...parts.map((p) => p.offsetLeft)) - 48;
        const right = Math.max(...parts.map((p) => p.offsetLeft + p.offsetWidth)) + 48;
        const sides = f.w >= 960 && left - 64 > f.w * 0.12;
        host.classList.toggle("is-sides", sides);
        host.classList.toggle("is-band", !sides);
        host.style.setProperty("--calm-l", `${left}px`);
        host.style.setProperty("--calm-r", `${right}px`);
        if (sides) {
          f.calm = [left, right];
          const a = $(".cta-actions", host);
          f.center = Math.round((a.offsetTop + a.offsetHeight / 2 - f.yInset - f.pitch / 2) / f.pitch);
          f.reachMax = 9.6;
        } else {
          f.calm = null;
          const meta = $(".cta-meta", host);
          const top = meta.offsetTop + meta.offsetHeight + 32;
          host.style.setProperty("--atmo-top", `${top}px`);
          const reach = clamp(Math.floor((f.h - top - 72) / 2 / f.pitch), 4, 8);
          f.center = Math.round((top + 48 - f.yInset) / f.pitch) + reach;
          f.reachMax = reach + 0.6;
          f.band = [Math.max(0, Math.floor((top - f.yInset) / f.pitch)), f.rows - 1];
        }
      },
    });
    const update = runField(field, host, (dt) => { field.pos += dt * RATE; return false; });
    new ResizeObserver(() => { field.measure(); field.draw(); }).observe(host);
    field.measure();
    field.draw();
    update();
  }

  // ---------- The nav logo fills from left to right once, like the status item while it transcribes ----------
  const LOGO = [1, 2, 4, 3, 5, 2, 1];
  function lightLogo(circles, counts) {
    counts.forEach((count, column) => {
      const first = Math.floor((5 - count) / 2);
      for (let row = 0; row < 5; row++) circles[column * 5 + row].setAttribute("class", row >= first && row < first + count ? "on" : "");
    });
  }
  function rippleLogo() {
    const circles = $$(".nav .brand .logo circle");
    if (circles.length !== 35 || reduce.matches) return;
    const task = { running: true, start: performance.now() };
    task.step = (dt, now) => {
      const p = Math.min(1, (now - task.start) / 1200);
      const head = -1.5 + p * 10;
      lightLogo(circles, LOGO.map((h, c) => {
        const d = c - head;
        if (d < -1) return h;
        if (d > 1) return 1;
        return Math.max(h, Math.round(5 - Math.abs(d) * 2));
      }));
      if (p >= 1) { lightLogo(circles, LOGO); task.running = false; fields.delete(task); }
    };
    fields.add(task);
    wake();
  }

  // ---------- Navigation ----------
  const nav = $("[data-nav]");
  const sentinel = document.createElement("div");
  sentinel.style.cssText = "position:absolute;top:0;left:0;width:1px;height:12px;pointer-events:none";
  $(".hero").prepend(sentinel);
  new IntersectionObserver((e) => nav.classList.toggle("scrolled", !e[0].isIntersecting)).observe(sentinel);

  const links = $$("[data-nav-links] a");
  const hl = $("[data-nav-hl]");
  let current = null;
  function moveHighlight(link) {
    if (!link) { hl.style.opacity = "0"; return; }
    hl.style.width = `${link.offsetWidth}px`;
    hl.style.transform = `translateX(${link.offsetLeft}px)`;
    hl.style.opacity = "1";
  }
  links.forEach((a) => {
    a.addEventListener("mouseenter", () => moveHighlight(a));
    a.addEventListener("focus", () => moveHighlight(a));
    a.addEventListener("blur", () => moveHighlight(current));
  });
  $("[data-nav-links]").addEventListener("mouseleave", () => moveHighlight(current));
  const sections = links.map((a) => document.querySelector(a.getAttribute("href")));
  const inView = new Set();
  const sectionObserver = new IntersectionObserver((entries) => {
    entries.forEach((e) => (e.isIntersecting ? inView.add(e.target) : inView.delete(e.target)));
    current = links[sections.findIndex((s) => inView.has(s))] || null;
    links.forEach((a) => (a === current ? a.setAttribute("aria-current", "true") : a.removeAttribute("aria-current")));
    moveHighlight(current);
  }, { rootMargin: "-45% 0px -50% 0px" });
  sections.forEach((s) => sectionObserver.observe(s));

  // ---------- Scroll reveals, once per element ----------
  if (!reduce.matches && "IntersectionObserver" in window) {
    const io = new IntersectionObserver((entries) => {
      entries.forEach((e) => { if (e.isIntersecting) { e.target.classList.add("in"); io.unobserve(e.target); } });
    }, { rootMargin: "0px 0px -8% 0px" });
    $$("[data-reveal]").forEach((el) => io.observe(el));
  } else {
    $$("[data-reveal]").forEach((el) => el.classList.add("in"));
  }

  // ---------- The recreated app ----------
  const SCRIPT = [
    { who: "you", from: 0.6, to: 3.6, text: "Thanks for joining. Let’s settle the launch date before Thursday." },
    { who: "col", from: 4.3, to: 7.9, text: "Design is ready. QA needs two more days on the importer." },
    { who: "col", from: 8.5, to: 10.7, text: "إذن ننقل الإطلاق إلى يوم الإثنين؟", lang: "ar" },
    { who: "you", from: 11.5, to: 13.6, text: "Monday works. I’ll tell support today." },
    { who: "col", from: 14.3, to: 16.9, text: "Je prépare les notes de version pour vendredi.", lang: "fr" },
  ];
  // When each side spoke in the saved meeting, in seconds of its 01:04.
  const SPOKE = [["you", 5, 14], ["col", 16, 29], ["col", 31, 37], ["you", 40, 46], ["col", 49, 58]];
  const LENGTH = 64;
  const LOOP = 19;
  const SAMPLE = 0.08;
  const HEIGHTS = [1, 2, 4, 3, 5, 2, 1];

  function voice(t, from, to, seed, rand) {
    if (t < from || t > to) return 0.03 + rand() * 0.03;
    const env = Math.pow(Math.sin((Math.PI * (t - from)) / (to - from)), 0.45);
    const syll = 0.5 + 0.5 * Math.abs(Math.sin(t * 8.7 + seed) * Math.sin(t * 3.3 + seed * 2.1));
    return clamp(env * syll * 0.98 + rand() * 0.1, 0, 1);
  }
  function levelsAt(t, rand) {
    const local = t % LOOP;
    const out = { you: 0.03 + rand() * 0.03, col: 0.03 + rand() * 0.03 };
    SCRIPT.forEach((line, i) => { if (local >= line.from && local <= line.to) out[line.who] = voice(local, line.from, line.to, i * 1.7, rand); });
    return out;
  }
  function historyUntil(t) {
    const rand = seeded(5);
    const h = [];
    for (let s = 0; s < t; s += SAMPLE) h.push(levelsAt(s, rand));
    return h;
  }

  // DotWaveform from Components.swift: history scrolls right to left, deep at the center line, lighter at the edges.
  const WAVE = { W: 356, H: 64, spacing: 6, d: 3.2 };
  WAVE.cols = Math.floor(WAVE.W / WAVE.spacing);
  WAVE.rows = Math.floor(WAVE.H / WAVE.spacing);
  WAVE.mid = (WAVE.rows - 1) / 2;
  WAVE.xi = (WAVE.W - WAVE.cols * WAVE.spacing) / 2;
  WAVE.yi = (WAVE.H - WAVE.rows * WAVE.spacing) / 2;
  function waveColumn(history, live, c) {
    const idx = history.length - WAVE.cols + c;
    const s = live && idx >= 0 ? history[idx] : null;
    if (s) {
      const level = Math.max(s.you, s.col);
      const you = s.you >= s.col;
      return { reach: level > 0.12 ? Math.pow(level, 1.4) * (WAVE.mid + 0.6) : -1, deep: you ? COLORS.youDeep : COLORS.colDeep, light: you ? COLORS.you : COLORS.col, alpha: 1 };
    }
    const edge = Math.min(c, WAVE.cols - 1 - c);
    let reach = -1;
    if (edge > 3) { const p = c * 0.45; reach = Math.abs(Math.sin(p) * 0.6 + Math.sin(p * 1.7) * 0.4) * WAVE.mid * 0.38; }
    return { reach, deep: COLORS.colDeep, light: COLORS.ink, alpha: 0.5 };
  }
  const wavePoint = (c, r) => [WAVE.xi + c * WAVE.spacing + WAVE.spacing / 2, WAVE.yi + r * WAVE.spacing + WAVE.spacing / 2];
  function drawWave(canvas, history, live) {
    const ctx = canvas._ctx || (canvas._ctx = fitCanvas(canvas, WAVE.W, WAVE.H, 3));
    ctx.clearRect(0, 0, WAVE.W, WAVE.H);
    for (let c = 0; c < WAVE.cols; c++) {
      const { reach, deep, light, alpha } = waveColumn(history, live, c);
      for (let r = 0; r < WAVE.rows; r++) {
        const dist = Math.abs(r - WAVE.mid);
        const [x, y] = wavePoint(c, r);
        if (dist > reach) { dot(ctx, x, y, WAVE.d / 2, rgba(COLORS.off, 0.12)); continue; }
        dot(ctx, x, y, WAVE.d / 2, rgba(mix(deep, light, Math.min(1, dist / Math.max(1, reach + 0.5))), alpha));
      }
    }
  }
  // The lit dots of a live waveform, in its 356 x 64 box: where the morph's dots land.
  function waveLit(history) {
    const out = [];
    for (let c = 0; c < WAVE.cols; c++) {
      const { reach, deep, light, alpha } = waveColumn(history, true, c);
      if (alpha !== 1 || reach < 0) continue;
      for (let r = 0; r < WAVE.rows; r++) {
        const dist = Math.abs(r - WAVE.mid);
        if (dist > reach) continue;
        const [x, y] = wavePoint(c, r);
        out.push({ x, y, fill: rgba(mix(deep, light, Math.min(1, dist / Math.max(1, reach + 0.5))), 1) });
      }
    }
    return out;
  }

  // The conversation map from TranscriptViews.swift: two rows of dots at a 5 pt pitch, You above, Colleagues below.
  function drawMap(canvas) {
    const w = canvas.clientWidth;
    if (!w) return;
    const ctx = fitCanvas(canvas, w, 12, 3);
    const pitch = 5;
    const columns = Math.max(1, Math.floor(w / pitch));
    for (let column = 0; column < columns; column++) {
      const t = ((column + 0.5) / columns) * LENGTH;
      const you = SPOKE.some(([who, a, b]) => who === "you" && t >= a && t <= b);
      const col = SPOKE.some(([who, a, b]) => who === "col" && t >= a && t <= b);
      const x = column * pitch + 0.9 + 1.6;
      dot(ctx, x, 2.6, 1.6, you ? rgba(COLORS.you, 1) : rgba(COLORS.off, 0.13));
      dot(ctx, x, 8.6, 1.6, col ? rgba(COLORS.col, 1) : rgba(COLORS.off, 0.13));
    }
  }

  function lineItem(line, enter) {
    const li = document.createElement("li");
    li.className = `${line.who}${line.lang === "ar" ? " rtl" : ""}${enter ? " enter" : ""}`;
    const i = document.createElement("i");
    const span = document.createElement("span");
    span.textContent = line.text;
    if (line.lang) span.lang = line.lang;
    if (line.lang === "ar") span.dir = "rtl";
    li.append(i, span);
    return li;
  }
  const setLines = (root, lines) => $("[data-live-lines]", root).replaceChildren(...lines.map((l) => lineItem(l)));
  function setTalk(root, share) {
    $("[data-talk-you]", root).style.flexGrow = String(Math.max(0.04, share));
    $("[data-talk-col]", root).style.flexGrow = String(Math.max(0.04, 1 - share));
    $("[data-talk-you-label]", root).textContent = `You ${Math.round(share * 100)}%`;
    $("[data-talk-col-label]", root).textContent = `${Math.round((1 - share) * 100)}% Colleagues`;
  }
  function setTitle(root, renamed, animate) {
    const title = $("[data-title]", root);
    const text = renamed ? "Launch moves to Monday" : "Meeting at 10:41";
    if (title.textContent === text) return;
    title.textContent = text;
    if (animate) { title.classList.remove("swap"); void title.offsetWidth; title.classList.add("swap"); }
  }
  function setStatus(root, renamed) {
    const status = $("[data-status]", root);
    status.textContent = renamed ? "Renamed by AI" : "Saved locally";
    status.parentElement.classList.toggle("renamed", renamed);
  }
  // The selected tab's fill slides to the tab: positions are read from the laid-out tabs, at any width.
  function measureTabs(root) {
    const tabs = $$("[data-tab]", root);
    if (!tabs[0] || !tabs[0].offsetWidth) return;
    tabs.forEach((t) => {
      root.style.setProperty(`--tx${t.dataset.tab}`, `${t.offsetLeft}px`);
      root.style.setProperty(`--tw${t.dataset.tab}`, `${t.offsetWidth}px`);
    });
  }
  function fitParts(root) {
    measureTabs(root);
    drawMap($("[data-map]", root));
  }

  // Versus: words only one model heard light up one at a time; Differences hides the rows where models agree.
  function lightMarks(root, schedule) {
    const marks = $$("mark", root);
    marks.forEach((m) => m.classList.remove("on"));
    if (!schedule || reduce.matches) { marks.forEach((m) => m.classList.add("on")); return; }
    marks.forEach((m, i) => schedule(() => m.classList.add("on"), 520 + i * 220));
  }
  function setVersus(pane, diff) {
    if (!pane) return;
    pane.classList.toggle("diff", diff);
    $$("[data-vs]", pane).forEach((b) => {
      const on = (b.dataset.vs === "diff") === diff;
      b.classList.toggle("on", on);
      b.setAttribute("aria-pressed", String(on));
    });
  }
  document.addEventListener("click", (e) => {
    const b = e.target.closest("[data-vs]");
    if (b) setVersus(b.closest("[data-versus]"), b.dataset.vs === "diff");
  });

  // The final look of each step, for frames that don't play.
  function staticState(root, step) {
    root.dataset.step = String(step);
    root.dataset.rec = "live";
    root.dataset.ai = step >= 3 ? "done" : "empty";
    setTitle(root, step >= 3, false);
    setStatus(root, false);
    setLines(root, SCRIPT.slice(0, 3));
    setTalk(root, 0.46);
    $("[data-timer]", root).textContent = "00:12";
    drawWave($("[data-panel-wave]", root), historyUntil(11.2), true);
    lightMarks(root, null);
  }

  // ---------- Privacy line: three pieces of text cross to the model; audio never does ----------
  const privacy = $("[data-privacy]");
  let privacyTimer = 0;
  function sendPrivacy(delay, instant) {
    clearTimeout(privacyTimer);
    if (instant) {
      privacy.classList.add("instant");
      privacy.classList.remove("sent");
      void privacy.offsetWidth;
      privacy.classList.remove("instant");
    }
    privacyTimer = setTimeout(() => privacy.classList.add("sent"), delay);
  }
  function resetPrivacy() { clearTimeout(privacyTimer); privacy.classList.remove("sent"); }
  new IntersectionObserver((e) => privacy.classList.toggle("is-live", e[0].isIntersecting)).observe(privacy);
  // Small screens have no active step: the line plays once when it is mostly in view.
  const privacyOnce = new IntersectionObserver((e) => {
    if (!e[0].isIntersecting || desktop.matches) return;
    privacyOnce.disconnect();
    sendPrivacy(reduce.matches ? 0 : 400, false);
  }, { threshold: 0.7 });
  privacyOnce.observe(privacy);

  // ---------- Wide screens: one sticky window that follows the steps ----------
  const steps = $$("[data-steps] .step");
  const wave = $("[data-panel-wave]", scene);
  const demo = { step: 0, timers: [], t: 0, history: [], shown: 0, talk: { you: 0, col: 0 }, rand: seeded(5) };
  const later = (fn, ms) => demo.timers.push(setTimeout(fn, ms));
  // The recreated app joins the shared loop; it runs only while the stage is on screen, and holds still during the morph.
  const demoTask = { running: false, active: false, visible: false, step: () => false };
  fields.add(demoTask);
  function syncDemo() {
    demoTask.running = demoTask.active && demoTask.visible && !document.hidden;
    if (demoTask.running) wake();
  }
  function runDemo(fn) {
    demoTask.step = (dt, now) => { if (!morph.active) fn(dt, now); return false; };
    demoTask.active = true;
    syncDemo();
  }
  function stopAll() {
    demo.timers.forEach(clearTimeout);
    demo.timers = [];
    demoTask.active = false;
    syncDemo();
  }
  // Fills the recorder with the first seconds of the meeting at once.
  function seedDemo(t) {
    const rand = seeded(5);
    Object.assign(demo, { t, history: [], talk: { you: 0, col: 0 }, rand });
    for (let s = 0; s < t; s += SAMPLE) {
      const v = levelsAt(s, rand);
      demo.history.push(v);
      if (v.you > 0.12) demo.talk.you += SAMPLE;
      if (v.col > 0.12) demo.talk.col += SAMPLE;
    }
    const lines = SCRIPT.filter((l) => t >= l.to + 0.35);
    demo.shown = lines.length;
    setLines(scene, lines);
    setTalk(scene, demo.talk.you / Math.max(0.01, demo.talk.you + demo.talk.col));
    $("[data-timer]", scene).textContent = stamp(t);
    drawWave(wave, demo.history, true);
  }

  function runRecorder() {
    scene.dataset.rec = "ready";
    $("[data-timer]", scene).textContent = "00:00";
    drawWave(wave, [], false);
    const btn = $("[data-rec-btn]", scene);
    later(() => btn.classList.add("press"), 700);
    later(() => {
      btn.classList.remove("press");
      Object.assign(demo, { t: 0, history: [], shown: 0, talk: { you: 0, col: 0 }, rand: seeded(5) });
      setLines(scene, []);
      setTalk(scene, 0.5);
      $("[data-talk-you-label]", scene).textContent = "You";
      $("[data-talk-col-label]", scene).textContent = "Colleagues";
      scene.dataset.rec = "live";
      let acc = 0;
      runDemo((dt) => {
        demo.t += dt;
        acc += dt;
        while (acc >= SAMPLE) {
          acc -= SAMPLE;
          const s = levelsAt(demo.t, demo.rand);
          demo.history.push(s);
          if (s.you > 0.12) demo.talk.you += SAMPLE;
          if (s.col > 0.12) demo.talk.col += SAMPLE;
        }
        if (demo.history.length > 300) demo.history.splice(0, demo.history.length - 300);
        const local = demo.t % LOOP;
        const due = Math.floor(demo.t / LOOP) * SCRIPT.length + SCRIPT.filter((l) => local >= l.to + 0.35).length;
        const list = $("[data-live-lines]", scene);
        while (demo.shown < due) {
          list.append(lineItem(SCRIPT[demo.shown % SCRIPT.length], true));
          demo.shown++;
          while (list.children.length > 3) list.firstElementChild.remove();
        }
        const total = demo.talk.you + demo.talk.col;
        if (total > 0.4) setTalk(scene, demo.talk.you / total);
        const shown = stamp(demo.t);
        const timer = $("[data-timer]", scene);
        if (timer.textContent !== shown) timer.textContent = shown;
        drawWave(wave, demo.history, true);
      });
    }, 900);
  }

  function runAnalysis() {
    scene.dataset.ai = "empty";
    setTitle(scene, false, false);
    setStatus(scene, false);
    const btn = $("[data-analyze-btn]", scene);
    const dots = $("[data-dots]", scene);
    if (!dots.children.length) dots.append(...Array.from({ length: 20 }, () => document.createElement("i")));
    later(() => btn.classList.add("press"), 800);
    later(() => {
      btn.classList.remove("press");
      scene.dataset.ai = "busy";
      const start = performance.now();
      runDemo((dt, now) => {
        const head = (Math.floor(((now - start) / 1000) * 14) % 26) - 3;
        $$("i", dots).forEach((d, i) => { d.style.opacity = String(Math.max(0.16, 1 - Math.abs(i - head) * 0.28)); });
      });
    }, 1000);
    later(() => {
      demoTask.active = false;
      syncDemo();
      scene.dataset.ai = "done";
      setTitle(scene, true, true);
      $("[data-titlewrap]", scene).classList.add("glow");
      setStatus(scene, true);
    }, 2600);
    later(() => {
      $("[data-titlewrap]", scene).classList.remove("glow");
      setStatus(scene, false);
    }, 5100);
  }

  function setStep(n) {
    if (n === demo.step) return;
    const previous = demo.step;
    demo.step = n;
    steps.forEach((s) => s.classList.toggle("is-active", Number(s.dataset.step) === n));
    stopAll();
    $("[data-titlewrap]", scene).classList.remove("glow");
    setStatus(scene, false);
    scene.dataset.step = String(n);
    if (n === 3) sendPrivacy(reduce.matches ? 0 : 1000, false);
    else resetPrivacy();
    if (n === 4) setVersus($("[data-versus]", scene), false);
    if (reduce.matches) { staticState(scene, n); return; }
    if (n === 1) runRecorder();
    if (n === 2) { scene.dataset.ai = "empty"; setTitle(scene, false, previous > 2); }
    if (n === 3) runAnalysis();
    if (n === 4) { scene.dataset.ai = "done"; setTitle(scene, true, previous < 3); lightMarks(scene, later); }
  }

  let stepObserver = null;
  function startDesktop() {
    if (stepObserver) return;
    fitParts(scene);
    new ResizeObserver(() => fitParts(scene)).observe(scene);
    new IntersectionObserver((e) => { demoTask.visible = e[0].isIntersecting; syncDemo(); }).observe($("[data-stage]"));
    setStep(1);
    // The line that picks the step runs through the middle of the window, below the nav.
    const nav = 64;
    const top = Math.round(innerHeight / 2 + nav / 2 - 16);
    stepObserver = new IntersectionObserver((entries) => {
      const hit = entries.filter((e) => e.isIntersecting).map((e) => Number(e.target.dataset.step));
      if (hit.length) setStep(hit[hit.length - 1]);
    }, { rootMargin: `-${top}px 0px -${innerHeight - top - 1}px 0px` });
    steps.forEach((s) => stepObserver.observe(s));
  }

  // ---------- The morph: lit dots of the hero waveform travel into the recorder's waveform ----------
  // Wide screens only. Progress is a pure function of scroll, so it reverses when scrolling up. Positions are
  // cached from layout on resize; the frame only reads the cached scroll position.
  const wide = matchMedia("(min-width: 1100px)");
  const morph = { running: false, active: false, failed: false, p: 0, sy: 0, geo: null, parts: null, canvas: null, ctx: null };
  fields.add(morph);
  const outExpo = (t) => (t >= 1 ? 1 : 1 - Math.pow(2, -10 * t));
  const morphOn = () => wide.matches && desktop.matches && !reduce.matches && hero && stepObserver;
  function morphGeometry() {
    const sticky = $(".stage-sticky");
    const f = hero.fieldEl.getBoundingClientRect();
    const st = sticky.getBoundingClientRect();
    const w = wave.getBoundingClientRect();
    const col = $(".stage-col").getBoundingClientRect();
    const stickyTop = parseFloat(getComputedStyle(sticky).top) || 0;
    const hold = 80; // below the nav: where the dots wait while the hero scrolls away
    const g = {
      hold, fieldLeft: f.left, sA: f.top + scrollY - hold, s1: col.top + scrollY - stickyTop,
      waveLeft: w.left, waveTop: stickyTop + (w.top - st.top), scale: w.width / WAVE.W, vw: innerWidth, vh: innerHeight,
    };
    return g.s1 > g.sA + 200 ? g : null;
  }
  function beginMorph(g) {
    if (hero.stopped || demo.step !== 1 || scene.dataset.rec !== "live") return false;
    const all = hero.field.litDots();
    if (all.length < 40) return false;
    const rand = seeded(7);
    const count = Math.min(220, all.length);
    const stride = all.length / count;
    const src = Array.from({ length: count }, (_, i) => all[Math.min(all.length - 1, Math.floor(i * stride + rand() * stride))]);
    if (demo.history.length < WAVE.cols || waveLit(demo.history).length < 40) seedDemo(5.2);
    const dst = waveLit(demo.history);
    if (!dst.length) return false;
    src.sort((a, b) => a.x - b.x);
    dst.sort((a, b) => a.x - b.x);
    morph.parts = src.map((s, i) => {
      const d = dst[Math.min(dst.length - 1, Math.floor((i * dst.length) / count))];
      return { sx: g.fieldLeft + s.x, sy: g.hold + s.y, tx: g.waveLeft + d.x * g.scale, ty: g.waveTop + d.y * g.scale, from: s.fill, to: d.fill, delay: (0.22 * i) / count, arc: 24 + rand() * 56 };
    });
    morph.rs = hero.field.r;
    morph.rt = (WAVE.d / 2) * g.scale;
    if (!morph.canvas) {
      morph.canvas = document.createElement("canvas");
      morph.canvas.className = "morph";
      morph.canvas.setAttribute("aria-hidden", "true");
      document.body.append(morph.canvas);
    }
    morph.canvas.style.display = "block";
    morph.ctx = fitCanvas(morph.canvas, g.vw, g.vh, 2);
    morph.active = true;
    return true;
  }
  function endMorph() {
    morph.failed = false;
    if (!morph.active) return;
    morph.active = false;
    morph.parts = null;
    morph.canvas.style.display = "none";
    hero.fieldEl.style.opacity = "";
    wave.style.opacity = "";
  }
  function drawMorph(p) {
    const { ctx, geo: g } = morph;
    ctx.clearRect(0, 0, g.vw, g.vh);
    const paths = new Map();
    for (const q of morph.parts) {
      const e = outExpo(clamp((p - q.delay) / 0.78, 0, 1));
      const x = q.sx + (q.tx - q.sx) * e;
      const y = q.sy + (q.ty - q.sy) * e - Math.sin(Math.PI * e) * q.arc;
      const r = morph.rs + (morph.rt - morph.rs) * e;
      const fill = e < 0.6 ? q.from : q.to;
      let path = paths.get(fill);
      if (!path) paths.set(fill, (path = new Path2D()));
      path.moveTo(x + r, y);
      path.arc(x, y, r, 0, Math.PI * 2);
    }
    ctx.globalAlpha = p > 0.93 ? (1 - p) / 0.07 : 1;
    paths.forEach((path, fill) => { ctx.fillStyle = fill; ctx.fill(path); });
    hero.fieldEl.style.opacity = String(1 - clamp(p / 0.12, 0, 1));
    wave.style.opacity = String(clamp((p - 0.9) / 0.1, 0, 1));
  }
  morph.step = () => {
    morph.running = false;
    const g = morph.geo;
    if (!g) return false;
    const p = clamp((morph.sy - g.sA) / (g.s1 - g.sA), 0, 1);
    morph.p = p;
    if (p <= 0 || p >= 1) { endMorph(); return false; }
    if (!morph.active) {
      if (morph.failed) return false;
      if (!beginMorph(g)) { morph.failed = true; return false; }
    }
    drawMorph(p);
    return false;
  };
  function onMorphScroll() {
    if (!morphOn()) { if (morph.active) endMorph(); return; }
    morph.sy = scrollY;
    if (!morph.geo) morph.geo = morphGeometry();
    if (!morph.geo) return;
    const p = clamp((morph.sy - morph.geo.sA) / (morph.geo.s1 - morph.geo.sA), 0, 1);
    if (morph.active || (p > 0 && p < 1) || p !== morph.p) { morph.running = true; wake(); }
  }
  addEventListener("scroll", onMorphScroll, { passive: true });
  addEventListener("resize", () => { morph.geo = null; endMorph(); onMorphScroll(); });
  if (document.fonts) document.fonts.ready.then(() => { morph.geo = null; });

  // ---------- Small screens: each step gets its own surface, built as it comes near ----------
  let sequence = null;
  function buildFrame(stepEl) {
    const copy = pristine.cloneNode(true);
    const holder = $(".step-media", stepEl);
    holder.append(copy);
    const n = Number(stepEl.dataset.step);
    staticState(copy, n);
    fitParts(copy);
    new ResizeObserver(() => fitParts(copy)).observe(copy);
    if (n === 4 && !reduce.matches) {
      lightMarks(copy, null);
      $$("mark", copy).forEach((m) => m.classList.remove("on"));
      const seen = new IntersectionObserver((e) => {
        if (!e[0].isIntersecting) return;
        seen.disconnect();
        lightMarks(copy, setTimeout);
      }, { threshold: 0.5 });
      seen.observe(copy);
    }
  }
  function buildSequence() {
    if (sequence) return;
    sequence = new IntersectionObserver((entries) => {
      entries.forEach((e) => {
        if (!e.isIntersecting) return;
        sequence.unobserve(e.target);
        buildFrame(e.target.closest(".step"));
      });
    }, { rootMargin: "300px 0px" });
    $$("[data-steps] .step-media").forEach((m) => sequence.observe(m));
  }

  const chooseLayout = () => (desktop.matches ? startDesktop() : buildSequence());
  chooseLayout();
  desktop.addEventListener("change", chooseLayout);
  const replay = () => { if (demo.step) { const n = demo.step; demo.step = 0; setStep(n); } };
  reduce.addEventListener("change", replay);
  document.addEventListener("visibilitychange", () => (document.hidden ? stopAll() : replay()));

  // ---------- Latest release, pre-releases included ----------
  const isOurs = (url) => typeof url === "string" && url.startsWith(`https://github.com/${C.repo}/`);
  const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
  function readCache() {
    try {
      const v = JSON.parse(localStorage.getItem(C.releaseCacheKey) || "null");
      return v && Date.now() - v.at < C.releaseCacheMinutes * 60000 ? v.release : null;
    } catch { return null; }
  }
  async function fetchRelease() {
    const cached = readCache();
    if (cached) return cached;
    const response = await fetch(C.releasesApi, { headers: { Accept: "application/vnd.github+json" } });
    if (!response.ok) throw new Error(`GitHub answered ${response.status}`);
    const list = await response.json();
    const item = Array.isArray(list) ? list[0] : null;
    if (!item) throw new Error("No release");
    const zip = (item.assets || []).find((a) => C.assetPattern.test(a.name));
    const release = {
      version: String(item.tag_name || "").replace(/^v/, ""),
      date: item.published_at, url: zip && zip.browser_download_url, size: zip && zip.size,
    };
    try { localStorage.setItem(C.releaseCacheKey, JSON.stringify({ at: Date.now(), release })); } catch { /* storage off */ }
    return release;
  }
  // The version lives in the download buttons; the line under them adds size and date.
  function applyRelease(release) {
    const version = release && /^\d+\.\d+\.\d+/.test(release.version) ? release.version : C.fallbackVersion;
    $$("[data-version]").forEach((el) => { el.textContent = version; });
    if (release && isOurs(release.url)) $$("[data-download]").forEach((a) => { a.href = release.url; });
    // Each segment stays on one line and keeps its separator, so a wrapped line never starts with a dot.
    const release2 = [];
    if (release && release.size) release2.push(`${Math.round(release.size / 1e6)} MB`);
    if (release && release.date) { const d = new Date(release.date); if (!Number.isNaN(d.getTime())) release2.push(`${d.getDate()} ${MONTHS[d.getMonth()]} ${d.getFullYear()}`); }
    const segments = [...C.requirements.split(" · "), ...release2];
    const line = $("[data-release-line]");
    line.replaceChildren();
    segments.forEach((text, i) => {
      const span = document.createElement("span");
      span.className = "nw";
      span.textContent = i < segments.length - 1 ? `${text}\u00a0·` : text;
      line.append(span, i < segments.length - 1 ? " " : "");
    });
  }
  fetchRelease().then(applyRelease, () => applyRelease(null));

  // ---------- Start the dot fields once the page has settled ----------
  setTimeout(rippleLogo, 250);
  const startFields = () => {
    startInstrument();
    const cta = $("canvas[data-atmo]");
    if (!cta) return;
    const near = new IntersectionObserver((entries) => {
      if (!entries[0].isIntersecting) return;
      near.disconnect();
      startBookend();
    }, { rootMargin: "600px 0px" });
    near.observe(cta.parentElement);
  };
  if (document.readyState === "complete") requestAnimationFrame(startFields);
  else window.addEventListener("load", () => ("requestIdleCallback" in window ? requestIdleCallback(startFields, { timeout: 400 }) : setTimeout(startFields, 100)), { once: true });
  if (document.fonts) document.fonts.ready.then(() => { if (desktop.matches) fitParts(scene); });
})();
