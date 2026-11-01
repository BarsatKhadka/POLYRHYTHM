// app.js -- the D7 playground front end.
//
// Calls peChipRun (defined by the js_of_ocaml build, playground.js), then
// renders the returned waveform as an SVG timing diagram and the schedulability
// certificate as a verdict banner. Pure client-side; no network.

"use strict";

const EXAMPLES = {
  "UART TX 0x55 (115200 @ 50MHz, 434-tick bit)": [
    "# UART transmit of byte 0x55 on pin 0, LSB-first.",
    "# start bit, 8 data bits (loop), stop bit. bit period = 434 ticks.",
    "load 0x55",
    "setc c0 7",
    "set p0 0 434      # start bit (line low)",
    "shift p0 434      # data bit, LSB-first",
    "brnz c0 ->3       # repeat shift 7 more times (8 bits total)",
    "set p0 1 434      # stop bit (line high)",
  ].join("\n"),
  "SPI-ish clock + data burst": [
    "# data on p1, clock pulses on p0, short delays.",
    "load 0xB4",
    "setc c0 7",
    "shift p1 10       # shift data bit out",
    "set p0 1 10       # clock high",
    "set p0 0 10       # clock low",
    "brnz c0 ->2",
  ].join("\n"),
  "Unschedulable (A2 fails) — loop too tight": [
    "# emits an appointment every 1 tick but the loop body costs 2 instrs",
    "# (4 clocks) per 1-tick gap, so the sequencer cannot keep up: A2 FAILS.",
    "load 0",
    "setc c0 20",
    "set p0 1 1",
    "brnz c0 ->2",
  ].join("\n"),
  "Reactive (WAITPIN) — certified up to the wait": [
    "set p0 1 10",
    "waitpin p8 1      # block until pin 8 reads high",
    "set p0 0 10",
  ].join("\n"),
  "Atomic multi-pin write (SETM)": [
    "# drive pins 0 and 1 to the staged values simultaneously.",
    "load 0x3",
    "setm 0x3 drive",
    "set p0 0 20",
  ].join("\n"),
};

const LVL = { "1": "hi", "0": "lo", "Z": "hiz" };
const COLORS = {
  hi:  getCss("--hi"),
  lo:  getCss("--lo"),
  hiz: getCss("--hiz"),
};
function getCss(v) {
  return getComputedStyle(document.documentElement).getPropertyValue(v).trim() || "#4ec9b0";
}
function isHigh(v) { return v === "1" || v === "Z"; }

// Reconstruct a pin's level over time from its edge events. Idle level is high
// (the emulator's VCD writer uses idle:L1). Returns [{t, v}] including an
// implicit idle segment at t=0 if the first event is later.
function trackSegments(events, pin) {
  const edges = events.filter(e => e.pin === pin).slice().sort((a, b) => a.t - b.t);
  const segs = [];
  if (edges.length === 0 || edges[0].t > 0) segs.push({ t: 0, v: "1" });
  for (const e of edges) segs.push({ t: e.t, v: e.v });
  return segs;
}

function renderWave(res) {
  const wave = document.getElementById("wave");
  wave.innerHTML = "";
  const pins = res.pins;
  if (!pins.length) { wave.innerHTML = '<p class="sub">No edges emitted.</p>'; return; }

  const padL = 48, padR = 20, padT = 10;
  const rowH = 44, gap = 14, hi = 10, lo = rowH - 12;
  const tmax = Math.max(res.tmax, 1);
  const innerW = 760;
  const W = padL + innerW + padR;
  const H = padT + pins.length * (rowH + gap);
  const x = t => padL + (t / tmax) * innerW;

  const NS = "http://www.w3.org/2000/svg";
  const svg = document.createElementNS(NS, "svg");
  svg.setAttribute("width", W);
  svg.setAttribute("height", H);
  svg.setAttribute("viewBox", `0 0 ${W} ${H}`);

  pins.forEach((pin, i) => {
    const y0 = padT + i * (rowH + gap);
    const yHi = y0 + hi, yLo = y0 + lo;

    // label
    const lbl = document.createElementNS(NS, "text");
    lbl.setAttribute("x", 6); lbl.setAttribute("y", y0 + rowH / 2);
    lbl.setAttribute("fill", getCss("--ink-dim"));
    lbl.setAttribute("font-size", "12"); lbl.setAttribute("font-family", "monospace");
    lbl.setAttribute("dominant-baseline", "middle");
    lbl.textContent = "p" + pin;
    svg.appendChild(lbl);

    const segs = trackSegments(res.events, pin);
    let px = x(0);
    let py = isHigh(segs[0].v) ? yHi : yLo;
    let curColor = COLORS[LVL[segs[0].v]];
    let d = `M ${px} ${py}`;
    const strokes = [];

    for (let k = 1; k < segs.length; k++) {
      const nx = x(segs[k].t);
      // horizontal run at current level
      d += ` L ${nx} ${py}`;
      // flush this colored run
      strokes.push({ d, color: curColor });
      // vertical transition
      const ny = isHigh(segs[k].v) ? yHi : yLo;
      curColor = COLORS[LVL[segs[k].v]];
      d = `M ${nx} ${py} L ${nx} ${ny}`;
      py = ny; px = nx;
    }
    // final run to the right edge
    d += ` L ${x(tmax)} ${py}`;
    strokes.push({ d, color: curColor });

    for (const s of strokes) {
      const p = document.createElementNS(NS, "path");
      p.setAttribute("d", s.d);
      p.setAttribute("fill", "none");
      p.setAttribute("stroke", s.color);
      p.setAttribute("stroke-width", "2");
      svg.appendChild(p);
    }
  });

  // time axis ticks
  const axisY = H - 2;
  for (let k = 0; k <= 4; k++) {
    const t = Math.round((tmax * k) / 4);
    const tx = x(t);
    const tk = document.createElementNS(NS, "text");
    tk.setAttribute("x", tx); tk.setAttribute("y", axisY);
    tk.setAttribute("fill", getCss("--ink-dim"));
    tk.setAttribute("font-size", "10"); tk.setAttribute("text-anchor", "middle");
    tk.textContent = t;
    svg.appendChild(tk);
  }

  wave.appendChild(svg);

  // details: disassembly, appointments, captures
  const det = document.getElementById("detail");
  const appts = res.appts.map(a => `+${a.delay} p${a.pin}=${a.value}`).join(", ") || "none";
  const caps = res.captures.map(c => `${c.kind}:${c.data}`).join(", ") || "none";
  det.innerHTML =
    "<summary>program, appointments &amp; captures</summary>" +
    '<table><tr><th>#</th><th>instruction</th></tr>' +
    res.instructions.map((s, i) => `<tr><td class="sub">${i}</td><td class="mono">${esc(s)}</td></tr>`).join("") +
    "</table>" +
    `<p class="sub">appointments (delta,pin,val): ${esc(appts)}</p>` +
    `<p class="sub">captures: ${esc(caps)}</p>`;
}

function renderCert(cert) {
  const el = document.getElementById("cert");
  let cls, head;
  if (cert.reactive) {
    cls = "warn";
    head = "REACTIVE — certified up to the WAITPIN";
  } else if (cert.ok) {
    cls = "pass";
    head = "TIMELY — A2 holds";
  } else {
    cls = "fail";
    head = "NOT TIMELY — A2 violated";
  }
  let body = `<div><b>${head}</b></div>`;
  body += `<div class="sub" style="margin-top:6px;">worst-case runway slack: ${esc(cert.slackText)}</div>`;
  if (cert.bad) {
    body += `<div class="sub">offending appointment: produced at clock ${cert.bad.clock}, deadline tick ${cert.bad.deadline}</div>`;
  }
  el.className = "verdict " + cls;
  el.innerHTML = body;
}

function esc(s) {
  return String(s).replace(/[&<>]/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;" }[c]));
}

function run() {
  const src = document.getElementById("src").value;
  const status = document.getElementById("status");
  if (typeof window.peChipRun !== "function") {
    status.textContent = "playground.js not loaded";
    return;
  }
  const res = window.peChipRun(src);
  if (!res.ok) {
    document.getElementById("cert").className = "verdict fail";
    document.getElementById("cert").innerHTML = `<b>Parse error</b><div class="err">${esc(res.error)}</div>`;
    document.getElementById("wave").innerHTML = "";
    document.getElementById("detail").innerHTML = "";
    status.textContent = "error";
    return;
  }
  renderCert(res.certificate);
  renderWave(res);
  status.textContent = `${res.events.length} edges, ${res.pins.length} pins`;
}

// wire up the UI
window.addEventListener("DOMContentLoaded", () => {
  const sel = document.getElementById("sample");
  Object.keys(EXAMPLES).forEach(name => {
    const o = document.createElement("option");
    o.value = name; o.textContent = name; sel.appendChild(o);
  });
  const first = Object.keys(EXAMPLES)[0];
  document.getElementById("src").value = EXAMPLES[first];
  sel.addEventListener("change", () => {
    document.getElementById("src").value = EXAMPLES[sel.value];
    run();
  });
  document.getElementById("run").addEventListener("click", run);
  run();
});
