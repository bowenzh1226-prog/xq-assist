// 给 arm64 Mach-O 追加 LC_LOAD_DYLIB（利用 header 后的 padding，不移动任何数据）
// 用法: node inject_dylib.js <input_macho> <dylib_load_path> [output]
const fs = require("fs");

const input = process.argv[2];
const loadPath = process.argv[3] || "@executable_path/Frameworks/libXQAI.dylib";
const output = process.argv[4] || input;

const buf = fs.readFileSync(input);
const u32 = (o) => buf.readUInt32LE(o);

if (u32(0) !== 0xfeedfacf) {
  console.error("不是 64 位 Mach-O");
  process.exit(1);
}

const ncmds = u32(16);
const sizeofcmds = u32(20);
const headerEnd = 32 + sizeofcmds;

let off = 32;
let firstSectionOffset = Number.MAX_SAFE_INTEGER;
let existing = [];

for (let i = 0; i < ncmds; i++) {
  const cmd = u32(off);
  const size = u32(off + 4);
  if (size < 8) break;

  if (cmd === 0x19) {
    const nsects = u32(off + 64);
    let s = off + 72;
    for (let k = 0; k < nsects; k++) {
      const secSize = Number(buf.readBigUInt64LE(s + 40));
      const secOff = u32(s + 48);
      if (secSize > 0 && secOff > 0) firstSectionOffset = Math.min(firstSectionOffset, secOff);
      s += 80;
    }
  }

  if (cmd === 0x0c) {
    const nameOff = u32(off + 8);
    let e = off + nameOff;
    while (e < off + size && buf[e] !== 0) e++;
    existing.push(buf.toString("utf8", off + nameOff, e));
  }

  off += size;
}

if (existing.includes(loadPath)) {
  console.log(`已存在 ${loadPath}，跳过`);
  process.exit(0);
}

const nameBytes = Buffer.from(loadPath + "\0", "utf8");
const cmdSize = Math.ceil((24 + nameBytes.length) / 8) * 8;
const padding = firstSectionOffset - headerEnd;

console.log(`ncmds=${ncmds} sizeofcmds=${sizeofcmds} headerEnd=${headerEnd}`);
console.log(`第一个 section 偏移=${firstSectionOffset} 可用空间=${padding} 需要=${cmdSize}`);

if (cmdSize > padding) {
  console.error("padding 不足，需要更复杂的段迁移，当前版本拒绝操作");
  process.exit(2);
}

const cmd = Buffer.alloc(cmdSize, 0);
cmd.writeUInt32LE(0x0c, 0);
cmd.writeUInt32LE(cmdSize, 4);
cmd.writeUInt32LE(24, 8);
cmd.writeUInt32LE(0, 12);
cmd.writeUInt32LE(0x10000, 16);
cmd.writeUInt32LE(0x10000, 20);
nameBytes.copy(cmd, 24);

cmd.copy(buf, headerEnd);
buf.writeUInt32LE(ncmds + 1, 16);
buf.writeUInt32LE(sizeofcmds + cmdSize, 20);

fs.writeFileSync(output, buf);
console.log(`已写入 ${loadPath}`);
console.log(`新 ncmds=${ncmds + 1} 新 sizeofcmds=${sizeofcmds + cmdSize}`);
