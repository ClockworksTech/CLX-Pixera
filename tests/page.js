// Tests for the waveform page's drawing logic (src/page.html), without a
// browser: the part of the script that doesn't touch the DOM runs in node.
//   node tests/page.js
// With CLX_RWF_DIR set to a folder of .rwf files, every one is parsed too.
"use strict";
const fs = require("fs");
const path = require("path");
const vm = require("vm");

const html = fs.readFileSync(path.join(__dirname, "..", "src", "page.html"), "utf8");
const script = /<script>([\s\S]*)<\/script>/.exec(html)[1].replace("/*@CONFIG@*/", "{}");
const sandbox = { atob, Math, DataView, Int8Array, Uint8Array, Array };
vm.runInNewContext(script + "\nthis.CLXWave = CLXWave;", sandbox);
const W = sandbox.CLXWave;

let checks = 0, failures = 0;
function check(cond, what) {
  checks++;
  if (!cond) { failures++; console.log("FAIL " + what); }
}

// A synthetic .rwf, as tests/encode.lua writes them.
function rwf(length, channels, peak, colors) {
  const size = 24 + length * channels * 2 + (colors ? 8 + length * 3 : 0);
  const buf = Buffer.alloc(size);
  [2, channels, 44100, 441, 8, length].forEach((v, i) => buf.writeInt32LE(v, i * 4));
  let o = 24;
  for (let p = 0; p < length; p++) for (let c = 0; c < channels; c++) {
    const [lo, hi] = peak(p, c);
    buf.writeInt8(lo, o++); buf.writeInt8(hi, o++);
  }
  if (colors) {
    buf.write("CLRS", o); o += 4; buf.writeInt32LE(length, o); o += 4;
    for (let p = 0; p < length; p++) { buf[o++] = p % 256; buf[o++] = 10; buf[o++] = 200; }
  }
  return buf;
}

const raw = rwf(1000, 2, (p, c) => [-(p % 100) - c, p % 100], true);
const wave = W.fromBase64(raw.toString("base64"));
check(wave && wave.length === 1000 && Math.abs(wave.duration - 10) < 1e-9 && Math.abs(wave.rate - 100) < 1e-9, "header");
check(wave.levels.length === 11 && wave.levels[10].min.length === 1, "pyramid down to one entry");
check(wave.levels[0].min[99] === -100 && wave.levels[0].max[99] === 99, "channels merged: min of mins, max of maxes");
check(wave.levels[10].min[0] === -100 && wave.levels[10].max[0] === 99, "top level holds the extremes");
check(W.parseRwf(new Uint8Array(raw.subarray(0, 200))) === null, "truncated refused");
check(W.fromBase64(rwf(10, 1, () => [-1, 1], false).toString("base64")).levels[0].rgb === null, "no colour table");

// Whole track into 100 columns: each covers 10 pixels.
let cols = W.columns(wave, 0, 1000, 100);
check(cols.length === 100 && cols.every(Boolean), "whole track fills every column");
check(cols[9].min === -100 && cols[9].max === 99, "column extremes");
check(cols[0].max >= 9 && cols[0].max <= 14, "a column reads at most half a column past its edge");
check(cols[0].rgb[1] === 10 && cols[0].rgb[2] === 200, "column colour averaged");
// The same span from a coarser level gives the same extremes.
cols = W.columns(wave, 0, 1000, 10);
check(cols.every((c) => c.min === -100 && c.max === 99), "coarse level keeps the peaks");
// A zoomed window hanging past the start: nothing drawn there.
cols = W.columns(wave, -50, 100, 100);
check(cols[0] === null && cols[49] === null && cols[50] !== null && cols[50].max === 0, "before the start is empty");
cols = W.columns(wave, 950, 100, 100);
check(cols[49] !== null && cols[50] === null, "past the end is empty");

// Views.
let v = W.window(1000, 1, 500, 0.5, null);
check(v.start === 0 && v.span === 1000, "zoom 1 is the whole track");
v = W.window(1000, 4, 500, 0.5, null);
check(v.span === 250 && v.start === 375, "zoomed: playhead centred");
v = W.window(1000, 4, 500, 0.25, null);
check(Math.abs((500 - v.start) / v.span - 0.25) < 1e-9, "anchor puts the playhead a quarter in");
v = W.window(1000, 4, 500, 0.5, 100);
check(v.start === -25, "a pan overrides following");

// The playhead between polls.
check(W.extrapolate({ position: 10, playing: true, pitch: 1.1 }, 0, 500) === 10.55, "runs on at the pitch");
check(W.extrapolate({ position: 10, playing: true, pitch: 1 }, 0, 5000) === 11, "for at most a second");
check(W.extrapolate({ position: 10, playing: false, pitch: 1 }, 0, 500) === 10, "not while stopped");
check(W.clock(65.25) === "1:05.3" && W.clock(-1) === "0:00.0", "clock");

const dir = process.env.CLX_RWF_DIR;
if (dir) {
  const files = fs.readdirSync(dir).filter((f) => f.endsWith(".rwf"));
  let good = 0;
  for (const f of files) {
    const w = W.fromBase64(fs.readFileSync(path.join(dir, f)).toString("base64"));
    if (w && w.duration > 0 && W.columns(w, 0, w.length, 1200).every(Boolean)) good++;
  }
  check(files.length > 0 && good === files.length, `every real .rwf parses and draws (${good}/${files.length})`);
}

console.log(`${checks} checks, ${failures === 0 ? "all passed" : failures + " FAILED"}`);
process.exit(failures === 0 ? 0 : 1);
