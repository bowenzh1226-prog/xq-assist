// 提取可打印字符串并按关键词输出上下文
const fs = require("fs");
const file = process.argv[2];
const keys = (process.argv[3] || "pikafish,nnue,uci,bestmove,position fen").split(",");
const buf = fs.readFileSync(file);

const strings = [];
let cur = "";
let start = 0;
for (let i = 0; i < buf.length; i++) {
  const c = buf[i];
  if (c >= 0x20 && c <= 0x7e) {
    if (cur.length === 0) start = i;
    cur += String.fromCharCode(c);
  } else {
    if (cur.length >= 5) strings.push({ s: cur, off: start });
    cur = "";
  }
}
if (cur.length >= 5) strings.push({ s: cur, off: start });

console.log(`字符串总数: ${strings.length}`);
for (const key of keys) {
  const hits = [];
  strings.forEach((item, i) => {
    if (item.s.toLowerCase().includes(key.toLowerCase())) hits.push(i);
  });
  console.log(`\n=== ${key} 命中 ${hits.length} ===`);
  const shown = new Set();
  for (const i of hits.slice(0, 8)) {
    for (let j = Math.max(0, i - 2); j <= Math.min(strings.length - 1, i + 2); j++) {
      if (shown.has(j)) continue;
      shown.add(j);
      console.log(`  0x${strings[j].off.toString(16)}  ${strings[j].s.slice(0, 160)}`);
    }
    console.log("  --");
  }
}
