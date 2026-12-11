// 解析 Mach-O 符号表与 __objc_methname，筛选引擎相关符号
const fs = require("fs");
const file = process.argv[2];
const buf = fs.readFileSync(file);
const u32 = (o) => buf.readUInt32LE(o);
const u64 = (o) => Number(buf.readBigUInt64LE(o));

const ncmds = u32(16);
let off = 32;
let symtab = null;
const sections = [];

for (let i = 0; i < ncmds && off < buf.length; i++) {
  const cmd = u32(off);
  const size = u32(off + 4);
  if (size < 8) break;

  if (cmd === 0x2) {
    symtab = { symoff: u32(off + 8), nsyms: u32(off + 12), stroff: u32(off + 16), strsize: u32(off + 20) };
  } else if (cmd === 0x19) {
    const nsects = u32(off + 64);
    let s = off + 72;
    for (let k = 0; k < nsects; k++) {
      const sectname = buf.toString("utf8", s, s + 16).replace(/\0.*$/, "");
      const segname = buf.toString("utf8", s + 16, s + 32).replace(/\0.*$/, "");
      const size2 = u64(s + 40);
      const offset = u32(s + 48);
      sections.push({ sectname, segname, size: size2, offset });
      s += 80;
    }
  }
  off += size;
}

function readCString(start) {
  let end = start;
  while (end < buf.length && buf[end] !== 0) end++;
  return buf.toString("utf8", start, end);
}

if (symtab) {
  const keys = ["AIManager", "Pikafish", "pikafish", "PikaFish"];
  const hits = [];
  for (let i = 0; i < symtab.nsyms; i++) {
    const base = symtab.symoff + i * 16;
    const strx = u32(base);
    const name = readCString(symtab.stroff + strx);
    if (keys.some((k) => name.includes(k))) hits.push(name);
  }
  console.log(`symtab 符号数=${symtab.nsyms}, 命中=${hits.length}`);
  hits.slice(0, 40).forEach((h) => console.log("  " + h));
}

const meth = sections.filter((s) => s.sectname === "__objc_methname");
if (meth.length) {
  const m = meth[0];
  let pos = m.offset;
  const end = m.offset + m.size;
  const names = [];
  while (pos < end) {
    const s = readCString(pos);
    if (s.length > 2) names.push(s);
    pos += s.length + 1;
  }
  const keys = ["pikafish", "Pikafish", "AIManager", "chess", "Chess", "board", "Board", "fen", "Fen", "FEN", "score", "Score", "ai", "AI"];
  const hits = names.filter((n) => keys.some((k) => n.includes(k)));
  console.log(`\n__objc_methname 总数=${names.length}, 命中=${hits.length}`);
  hits.slice(0, 80).forEach((h) => console.log("  " + h));
}
