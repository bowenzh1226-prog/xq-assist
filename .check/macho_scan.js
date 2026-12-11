// 扫描 Mach-O：加密状态、已加载 dylib、引擎相关字符串
const fs = require("fs");

const file = process.argv[2];
const buf = fs.readFileSync(file);
const le32 = (b, o) => b.readUInt32LE(o);
const be32 = (b, o) => b.readUInt32BE(o);

function parseSlice(b, base, size, label) {
  let magic = le32(b, base);
  const is64 = magic === 0xfeedfacf;
  if (!is64) {
    console.log(`  [${label}] magic=${magic.toString(16)} 非 64 位`);
    return;
  }
  const cputype = le32(b, base + 4);
  const ncmds = le32(b, base + 16);
  let off = base + 32;
  let cryptid = -1;
  let dylibs = [];

  for (let i = 0; i < ncmds && off + 8 <= base + size; i++) {
    const cmd = le32(b, off);
    const cmdsize = le32(b, off + 4);
    if (cmdsize < 8) break;
    if (cmd === 0x2c) {
      cryptid = le32(b, off + 16);
    } else if (cmd === 0xc || cmd === 0x8000001c) {
      const nameOff = le32(b, off + 8);
      const start = off + nameOff;
      let end = start;
      while (end < off + cmdsize && b[end] !== 0) end++;
      dylibs.push(b.slice(start, end).toString("utf8"));
    }
    off += cmdsize;
  }

  console.log(`  [${label}] cputype=0x${cputype.toString(16)} cryptid=${cryptid} dylibs=${dylibs.length}`);
  for (const d of dylibs) console.log(`     -> ${d}`);
}

const m = be32(buf, 0);
if (m === 0xcafebabe) {
  const n = be32(buf, 4);
  console.log(`FAT 架构数=${n} 文件大小=${buf.length}`);
  for (let i = 0; i < n; i++) {
    const a = 8 + i * 20;
    const cpu = be32(buf, a);
    const off = be32(buf, a + 8);
    const size = be32(buf, a + 12);
    parseSlice(buf, off, size, cpu === 0x0100000c ? "arm64" : "cpu_" + cpu.toString(16));
  }
} else {
  console.log(`单架构 magic=0x${le32(buf, 0).toString(16)} 文件大小=${buf.length}`);
  parseSlice(buf, 0, buf.length, "single");
}

const text = buf.toString("latin1");
for (const key of ["pikafish", "nnue", "bestmove", "position fen", "go depth", "uci", "TSS", "AceSDK", "TP2", "jailbreak", "frida"]) {
  let count = 0;
  let idx = 0;
  while ((idx = text.indexOf(key, idx)) !== -1 && count < 5) {
    count++;
    idx += key.length;
  }
  if (count > 0) console.log(`  str "${key}" x${count}`);
}
