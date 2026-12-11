// 解析 IosPikafish 类的完整方法列表
const fs = require("fs");
const file = process.argv[2];
const buf = fs.readFileSync(file);
const u32 = (o) => buf.readUInt32LE(o);
const i32 = (o) => buf.readInt32LE(o);
const u64 = (o) => Number(buf.readBigUInt64LE(o));

const ncmds = u32(16);
const sizeofcmds = u32(20);
let off = 32;
const segs = [];
const sections = [];

for (let i = 0; i < ncmds && off < buf.length; i++) {
  const cmd = u32(off);
  const size = u32(off + 4);
  if (size < 8) break;
  if (cmd === 0x19) {
    segs.push({
      name: buf.toString("utf8", off + 8, off + 24).replace(/\0.*$/, ""),
      vmaddr: u64(off + 24),
      vmsize: u64(off + 32),
      fileoff: u64(off + 40),
      filesize: u64(off + 48),
    });
    const nsects = u32(off + 64);
    let s = off + 72;
    for (let k = 0; k < nsects; k++) {
      sections.push({
        sectname: buf.toString("utf8", s, s + 16).replace(/\0.*$/, ""),
        segname: buf.toString("utf8", s + 16, s + 32).replace(/\0.*$/, ""),
        addr: u64(s + 32),
        size: u64(s + 40),
        offset: u32(s + 48),
      });
      s += 80;
    }
  }
  off += size;
}

function toFile(addr) {
  for (const s of segs) {
    if (addr >= s.vmaddr && addr < s.vmaddr + s.vmsize) return s.fileoff + (addr - s.vmaddr);
  }
  return null;
}

function cstr(addr) {
  const o = toFile(addr);
  if (o === null || o >= buf.length) return null;
  let e = o;
  while (e < buf.length && buf[e] !== 0) e++;
  return buf.toString("utf8", o, e);
}

const firstSectionOffset = Math.min(...sections.filter((s) => s.size > 0 && s.offset > 0).map((s) => s.offset));
console.log(`headerEnd=${32 + sizeofcmds} 第一个 section 偏移=${firstSectionOffset} padding=${firstSectionOffset - (32 + sizeofcmds)}`);
console.log("前 8 个 section:");
sections.slice(0, 8).forEach((s) => console.log(`  ${s.segname},${s.sectname} offset=${s.offset} size=${s.size}`));

const classlist = sections.find((s) => s.sectname === "__objc_classlist");
if (!classlist) {
  console.log("没有 __objc_classlist");
  process.exit(0);
}

const count = classlist.size / 8;
console.log(`objc 类数量=${count}`);

for (let i = 0; i < count; i++) {
  const classPtr = u64(classlist.offset + i * 8);
  const classOff = toFile(classPtr);
  if (classOff === null) continue;
  const dataPtr = u64(classOff + 32);
  const dataOff = toFile(dataPtr - (dataPtr % 8));
  if (dataOff === null) continue;
  const namePtr = u64(dataOff + 24);
  const name = cstr(namePtr);
  if (!name || !name.includes("Pikafish")) continue;

  console.log(`\n=== 类 ${name} ===`);
  const methodsPtr = u64(dataOff + 32);
  const methodsOff = toFile(methodsPtr);
  if (methodsOff === null) {
    console.log("  无方法表");
    continue;
  }
  const entsize = u32(methodsOff);
  const mcount = u32(methodsOff + 4);
  const relative = (entsize & 0x80000000) !== 0;
  const step = entsize & 0x0000ffff;
  console.log(`  方法数=${mcount} relative=${relative} entsize=${step}`);
  for (let j = 0; j < mcount; j++) {
    const entry = methodsOff + 8 + j * step;
    let sel;
    if (relative) {
      const selOff = i32(entry);
      sel = cstr((methodsPtr + selOff) >>> 0);
    } else {
      sel = cstr(u64(entry));
    }
    if (sel) console.log(`  -[${name} ${sel}]`);
  }
}
