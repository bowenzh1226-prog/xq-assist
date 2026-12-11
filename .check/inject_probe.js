// 探测：load commands 空间、objc 类名、引擎相关方法名
const fs = require("fs");
const file = process.argv[2];
const buf = fs.readFileSync(file);
const u32 = (o) => buf.readUInt32LE(o);
const u64 = (o) => Number(buf.readBigUInt64LE(o));

const ncmds = u32(16);
const sizeofcmds = u32(20);
let off = 32;
let textFileoff = null;
const sections = [];

for (let i = 0; i < ncmds && off < buf.length; i++) {
  const cmd = u32(off);
  const size = u32(off + 4);
  if (size < 8) break;
  if (cmd === 0x19) {
    const segname = buf.toString("utf8", off + 8, off + 24).replace(/\0.*$/, "");
    const fileoff = u64(off + 40);
    if (segname === "__TEXT" && textFileoff === null) textFileoff = fileoff;
    const nsects = u32(off + 64);
    let s = off + 72;
    for (let k = 0; k < nsects; k++) {
      sections.push({
        sectname: buf.toString("utf8", s, s + 16).replace(/\0.*$/, ""),
        segname: buf.toString("utf8", s + 16, s + 32).replace(/\0.*$/, ""),
        size: u64(s + 40),
        offset: u32(s + 48),
      });
      s += 80;
    }
  }
  off += size;
}

const headerEnd = 32 + sizeofcmds;
console.log(`ncmds=${ncmds} sizeofcmds=${sizeofcmds} headerEnd=${headerEnd}`);
console.log(`__TEXT.fileoff=${textFileoff} 可用 padding=${textFileoff - headerEnd} 字节`);
console.log(`每个 LC_LOAD_DYLIB 约需 ${8 + 24 + "@executable_path/Frameworks/libXQAI.dylib".length + 1} 字节（含对齐取整到 8）`);

function dumpSection(sectname, filter) {
  const sec = sections.find((s) => s.sectname === sectname);
  if (!sec) return [];
  const out = [];
  let pos = sec.offset;
  const end = sec.offset + sec.size;
  while (pos < end) {
    let e = pos;
    while (e < end && buf[e] !== 0) e++;
    const s = buf.toString("utf8", pos, e);
    if (s.length >= 3) out.push(s);
    pos = e + 1;
  }
  return filter ? out.filter(filter) : out;
}

const classes = dumpSection("__objc_classname", (s) =>
  /pikafish|Pikafish|Chess|chess|AI|Ai/i.test(s) && !/^(AI|Ai)$/.test(s)
);
console.log(`\n=== 类名命中 ${classes.length} ===`);
classes.slice(0, 60).forEach((c) => console.log("  " + c));

const methods = dumpSection("__objc_methname", (s) =>
  /pikafish|Pikafish|AIManager|BestMove|bestMove|bestmove|EvaluateBoard|evaluateBoard|startEngine|setDepth|getFen|getFEN|analyze|Analyse|thinkTime|moveList|MoveList/i.test(s)
);
console.log(`\n=== 方法名命中 ${methods.length} ===`);
methods.slice(0, 120).forEach((m) => console.log("  " + m));
