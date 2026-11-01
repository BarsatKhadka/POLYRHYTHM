// smoke.js -- headless validation of the D7 playground.
//
// Loads the js_of_ocaml build output (playground.js), which attaches peChipRun
// to the global object, then runs known programs and asserts the waveform and
// the schedulability certificate. Run with:  node web/smoke.js
//
// This is the "does the compiled JS actually emulate correctly" check; the
// browser (index.html) uses the exact same peChipRun.

"use strict";
const path = require("path");
require(path.join(__dirname, "playground.js"));

let pass = true;
function fail(msg) { console.error("FAIL:", msg); pass = false; }

if (typeof global.peChipRun !== "function") {
  fail("peChipRun not exported by playground.js");
  process.exit(1);
}

// --- 1. UART TX 0x55 on pin 0: start bit, 8 data bits LSB-first, stop bit. ---
const uart = [
  "load 0x55",
  "setc c0 7",
  "set p0 0 434",
  "shift p0 434",
  "brnz c0 ->3",
  "set p0 1 434",
].join("\n");

const r = global.peChipRun(uart);
if (!r.ok) fail("UART program errored: " + r.error);
else {
  const bits = r.events.map(e => e.v).join("");
  // start=0, 0x55 LSB-first = 1,0,1,0,1,0,1,0, stop=1
  const want = "0" + "10101010" + "1";
  if (bits !== want) fail(`UART waveform ${bits} != ${want}`);
  // monotone edge times, step 434
  const times = r.events.map(e => e.t);
  const okTimes = times.every((t, i) => t === i * 434);
  if (!okTimes) fail("UART edge times not stepping by 434: " + times.join(","));
  if (!r.certificate.ok) fail("UART should certify timely (A2 holds)");
  console.log(`UART: ${r.events.length} edges, levels=${bits}, slack=${r.certificate.slackText} -> ${r.certificate.ok ? "TIMELY" : "FAIL"}`);
}

// --- 2. Deliberately unschedulable program: A2 must be flagged as violated. ---
const bad = ["load 0", "setc c0 20", "set p0 1 1", "brnz c0 ->2"].join("\n");
const rb = global.peChipRun(bad);
if (rb.certificate.ok) fail("unschedulable program should NOT certify");
if (!rb.certificate.bad) fail("unschedulable program should report offending appointment");
console.log(`UNSCHED: slack=${rb.certificate.slack} -> ${rb.certificate.ok ? "FAIL (certified!)" : "correctly flagged NOT timely"}`);

// --- 3. Reactive program: certified up to the WAITPIN. ---
const react = ["set p0 1 10", "waitpin p8 1", "set p0 0 10"].join("\n");
const rr = global.peChipRun(react);
if (!rr.certificate.reactive) fail("WAITPIN program should be reactive");
console.log(`REACTIVE: reactive=${rr.certificate.reactive}`);

// --- 4. Parse error is reported, not thrown. ---
const re = global.peChipRun("frobnicate p0");
if (re.ok || !re.error) fail("bad mnemonic should report an error object");
else console.log("PARSE-ERR: reported ->", re.error);

console.log(pass ? "\nSMOKE TEST PASSED" : "\nSMOKE TEST FAILED");
process.exit(pass ? 0 : 1);
