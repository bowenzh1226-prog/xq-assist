// 与 Swift 版一一对应的规则自检：FEN 解析、走法生成、中文记法
const START = "rnbakabnr/9/1c5c1/p1p1p1p1p/9/9/P1P1P1P1P/1C5C1/9/RNBAKABNR w - - 0 1";

function parseFEN(fen) {
  const rows = fen.trim().split(/\s+/)[0].split("/");
  const cells = new Array(90).fill(null);
  for (let i = 0; i < 10; i++) {
    const y = 9 - i;
    let x = 0;
    for (const ch of rows[i]) {
      if (/\d/.test(ch)) {
        x += Number(ch);
      } else {
        const side = ch === ch.toUpperCase() ? "red" : "black";
        cells[y * 9 + x] = { side, kind: ch.toLowerCase() };
        x++;
      }
    }
  }
  return { cells, side: fen.trim().split(/\s+/)[1] === "b" ? "black" : "red" };
}

const valid = (x, y) => x >= 0 && x <= 8 && y >= 0 && y <= 9;
const at = (b, x, y) => (valid(x, y) ? b.cells[y * 9 + x] : undefined);
const occupied = (b, x, y) => !!at(b, x, y);
const palace = (x, y, side) =>
  x >= 3 && x <= 5 && (side === "red" ? y >= 0 && y <= 2 : y >= 7 && y <= 9);
const ownHalf = (x, y, side) => (side === "red" ? y <= 4 : y >= 5);
const crossed = (y, side) => (side === "red" ? y >= 5 : y <= 4);

function generate(b, side) {
  const moves = [];
  const push = (fx, fy, tx, ty) => {
    if (!valid(tx, ty)) return;
    const q = at(b, tx, ty);
    if (q && q.side === side) return;
    moves.push({ fx, fy, tx, ty });
  };

  for (let y = 0; y <= 9; y++) {
    for (let x = 0; x <= 8; x++) {
      const p = at(b, x, y);
      if (!p || p.side !== side) continue;

      switch (p.kind) {
        case "k":
          for (const [dx, dy] of [[0, 1], [0, -1], [1, 0], [-1, 0]]) {
            if (palace(x + dx, y + dy, side)) push(x, y, x + dx, y + dy);
          }
          break;
        case "a":
          for (const [dx, dy] of [[1, 1], [1, -1], [-1, 1], [-1, -1]]) {
            if (palace(x + dx, y + dy, side)) push(x, y, x + dx, y + dy);
          }
          break;
        case "b":
          for (const [dx, dy] of [[2, 2], [2, -2], [-2, 2], [-2, -2]]) {
            if (occupied(b, x + dx / 2, y + dy / 2)) continue;
            const tx = x + dx, ty = y + dy;
            if (!valid(tx, ty) || !ownHalf(tx, ty, side)) continue;
            push(x, y, tx, ty);
          }
          break;
        case "n":
          for (const [lx, ly, mx, my] of [
            [0, 1, 1, 2], [0, 1, -1, 2], [0, -1, 1, -2], [0, -1, -1, -2],
            [1, 0, 2, 1], [1, 0, 2, -1], [-1, 0, -2, 1], [-1, 0, -2, -1]
          ]) {
            if (occupied(b, x + lx, y + ly)) continue;
            push(x, y, x + mx, y + my);
          }
          break;
        case "r":
        case "c": {
          const cannon = p.kind === "c";
          for (const [dx, dy] of [[1, 0], [-1, 0], [0, 1], [0, -1]]) {
            let cx = x + dx, cy = y + dy, screen = false;
            while (valid(cx, cy)) {
              const q = at(b, cx, cy);
              if (q) {
                if (cannon) {
                  if (screen) {
                    if (q.side !== side) moves.push({ fx: x, fy: y, tx: cx, ty: cy });
                    break;
                  }
                  screen = true;
                } else {
                  if (q.side !== side) moves.push({ fx: x, fy: y, tx: cx, ty: cy });
                  break;
                }
              } else if (!cannon || !screen) {
                moves.push({ fx: x, fy: y, tx: cx, ty: cy });
              }
              cx += dx;
              cy += dy;
            }
          }
          break;
        }
        case "p": {
          const fwd = side === "red" ? 1 : -1;
          push(x, y, x, y + fwd);
          if (crossed(y, side)) {
            push(x, y, x - 1, y);
            push(x, y, x + 1, y);
          }
          break;
        }
      }
    }
  }
  return moves;
}

function kingSquare(b, side) {
  for (let y = 0; y <= 9; y++)
    for (let x = 0; x <= 8; x++) {
      const p = at(b, x, y);
      if (p && p.side === side && p.kind === "k") return { x, y };
    }
  return null;
}

function kingsFace(b) {
  const r = kingSquare(b, "red");
  const k = kingSquare(b, "black");
  if (!r || !k || r.x !== k.x) return false;
  const lo = Math.min(r.y, k.y), hi = Math.max(r.y, k.y);
  for (let y = lo + 1; y < hi; y++) if (occupied(b, r.x, y)) return false;
  return true;
}

function attacked(b, sq, bySide) {
  for (let y = 0; y <= 9; y++)
    for (let x = 0; x <= 8; x++) {
      const p = at(b, x, y);
      if (!p || p.side !== bySide) continue;
      const dx = sq.x - x, dy = sq.y - y;
      let hit = false;
      if (p.kind === "k") hit = Math.abs(dx) + Math.abs(dy) === 1 && palace(sq.x, sq.y, bySide);
      else if (p.kind === "a") hit = Math.abs(dx) === 1 && Math.abs(dy) === 1 && palace(sq.x, sq.y, bySide);
      else if (p.kind === "b") {
        hit = Math.abs(dx) === 2 && Math.abs(dy) === 2 && ownHalf(sq.x, sq.y, bySide) &&
          !occupied(b, x + dx / 2, y + dy / 2);
      } else if (p.kind === "n") {
        if ((Math.abs(dx) === 1 && Math.abs(dy) === 2) || (Math.abs(dx) === 2 && Math.abs(dy) === 1)) {
          const leg = Math.abs(dx) === 1
            ? { x, y: y + (dy > 0 ? 1 : -1) }
            : { x: x + (dx > 0 ? 1 : -1), y };
          hit = !occupied(b, leg.x, leg.y);
        }
      } else if (p.kind === "r" || p.kind === "c") {
        if (dx === 0 || dy === 0) {
          let count = 0;
          if (dx === 0) {
            for (let yy = Math.min(y, sq.y) + 1; yy < Math.max(y, sq.y); yy++) if (occupied(b, x, yy)) count++;
          } else {
            for (let xx = Math.min(x, sq.x) + 1; xx < Math.max(x, sq.x); xx++) if (occupied(b, xx, y)) count++;
          }
          hit = p.kind === "r" ? count === 0 : count === 1;
        }
      } else if (p.kind === "p") {
        const fwd = bySide === "red" ? 1 : -1;
        hit = (dx === 0 && dy === fwd) || (crossed(y, bySide) && Math.abs(dx) === 1 && dy === 0);
      }
      if (hit) return true;
    }
  return false;
}

function inCheck(b, side) {
  const k = kingSquare(b, side);
  if (!k) return true;
  if (kingsFace(b)) return true;
  return attacked(b, k, side === "red" ? "black" : "red");
}

function apply(b, mv) {
  const captured = at(b, mv.tx, mv.ty);
  b.cells[mv.ty * 9 + mv.tx] = b.cells[mv.fy * 9 + mv.fx];
  b.cells[mv.fy * 9 + mv.fx] = null;
  const save = b.side;
  b.side = b.side === "red" ? "black" : "red";
  return { captured, save };
}

function undo(b, mv, info) {
  b.cells[mv.fy * 9 + mv.fx] = b.cells[mv.ty * 9 + mv.tx];
  b.cells[mv.ty * 9 + mv.tx] = info.captured || null;
  b.side = info.save;
}

function legal(b, side) {
  return generate(b, side).filter((mv) => {
    const info = apply(b, mv);
    const bad = inCheck(b, side);
    undo(b, mv, info);
    return !bad;
  });
}

const RED = ["一", "二", "三", "四", "五", "六", "七", "八", "九"];
const BLACK = ["1", "2", "3", "4", "5", "6", "7", "8", "9"];
const NAME = {
  red: { k: "帅", a: "仕", b: "相", n: "马", r: "车", c: "炮", p: "兵" },
  black: { k: "将", a: "士", b: "象", n: "马", r: "车", c: "炮", p: "卒" }
};
const num = (n, side) => (side === "red" ? RED : BLACK)[Math.max(0, Math.min(8, n - 1))];
const fileLabel = (x, side) => num(side === "red" ? 9 - x : x + 1, side);

function notation(b, mv) {
  const p = at(b, mv.fx, mv.fy);
  const name = NAME[p.side][p.kind];
  const same = [];
  for (let y = 0; y <= 9; y++) {
    const q = at(b, mv.fx, y);
    if (q && q.side === p.side && q.kind === p.kind) same.push(y);
  }
  let head;
  if (same.length >= 2 && p.kind !== "k") {
    const sorted = same.slice().sort((a, c) => (p.side === "red" ? c - a : a - c));
    const idx = sorted.indexOf(mv.fy);
    head = same.length === 2 ? (idx === 0 ? "前" : "后") : ["前", "中", "后"][Math.min(idx, 2)];
  } else {
    head = fileLabel(mv.fx, p.side);
  }
  if (mv.ty === mv.fy) return name + head + "平" + fileLabel(mv.tx, p.side);
  const forward = p.side === "red" ? mv.ty > mv.fy : mv.ty < mv.fy;
  const action = forward ? "进" : "退";
  if (["n", "a", "b"].includes(p.kind)) return name + head + action + fileLabel(mv.tx, p.side);
  return name + head + action + num(Math.abs(mv.ty - mv.fy), p.side);
}

function run(fen) {
  const b = parseFEN(fen);
  const mv = legal(b, b.side);
  return { count: mv.length, fen: fen.split(" ")[0] };
}

module.exports = {
  START,
  parseFEN,
  valid,
  at,
  occupied,
  palace,
  ownHalf,
  crossed,
  generate,
  kingSquare,
  kingsFace,
  attacked,
  inCheck,
  apply,
  undo,
  legal,
  notation,
  num,
  fileLabel,
  RED,
  BLACK,
  NAME
};

if (require.main === module) {
  const start = parseFEN(START);
  console.log("FEN 往返:", JSON.stringify(start.cells.filter(Boolean).length), "子");
  const moves = legal(start, "red");
  console.log("开局红方合法走法:", moves.length, moves.length === 44 ? "✅ 44" : "❌ 期望 44");

  const find = (fx, fy, tx, ty) => ({ fx, fy, tx, ty });
  console.log("h2e2 →", notation(start, find(7, 2, 4, 2)), "期望 炮二平五");
  console.log("b0c2 →", notation(start, find(1, 0, 2, 2)), "期望 马八进七");
  console.log("b2b9 →", notation(start, find(1, 2, 1, 9)), "期望 炮八进七(吃马)");

  const mid = "r1ea1k1r1/4a4/2n1b1n2/p1p1p1p1p/9/9/P1P1P1P1P/1C2B1N2/4A4/R2AKA2R w - - 0 1";
  try {
    const r = run(mid);
    console.log("中局走法数:", r.count);
  } catch (e) {
    console.log("中局异常:", e.message);
  }
}
