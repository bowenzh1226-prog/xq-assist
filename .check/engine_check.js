// 与 Swift SearchEngine 等价的搜索自检：吃子选择、自对弈合法率、记法联动
const R = require("./rules_check.js");

const VALUE = { k: 0, a: 120, b: 120, n: 280, r: 600, c: 290, p: 30 };

function positional(p, x, y) {
  const advance = p.side === "red" ? y : 9 - y;
  switch (p.kind) {
    case "p": return advance * 4 + (R.crossed(y, p.side) ? 12 : 0);
    case "n": return (x === 4 ? 8 : 0) + Math.floor(advance / 3);
    case "c": return x === 4 || y === 4 ? 6 : 0;
    case "r": return Math.floor(advance / 4) + (advance >= 8 ? 25 : 0);
    default: return 0;
  }
}

function kingMobility(b, side) {
  const k = R.kingSquare(b, side);
  if (!k) return 0;
  let count = 0;
  for (const [dx, dy] of [[0, 1], [0, -1], [1, 0], [-1, 0]]) {
    const tx = k.x + dx, ty = k.y + dy;
    if (!R.palace(tx, ty, side)) continue;
    const q = R.at(b, tx, ty);
    if (q && q.side === side) continue;
    count++;
  }
  return count;
}

function evaluate(b, side) {
  let score = 0;
  for (let y = 0; y <= 9; y++) {
    for (let x = 0; x <= 8; x++) {
      const p = R.at(b, x, y);
      if (!p) continue;
      const v = (VALUE[p.kind] || 0) + positional(p, x, y);
      score += p.side === side ? v : -v;
    }
  }
  const opponent = side === "red" ? "black" : "red";
  score += (3 - kingMobility(b, opponent)) * 15;
  score -= (3 - kingMobility(b, side)) * 15;
  return score;
}

const MATE = 100000;
const INF = 1000000;

function makeSearcher() {
  let nodes = 0;
  let deadline = Infinity;
  let out = false;
  let rootBest = null;
  const table = new Map();

  function hash(b) {
    let h = 1469598103934665603n;
    for (let i = 0; i < 90; i++) {
      const p = b.cells[i];
      if (p) {
        const code = BigInt(p.side === "red" ? 0 : 7) * 7n + BigInt("kabnrcp".indexOf(p.kind) + 1) + BigInt(i) * 31n;
        h ^= code * 1099511628211n;
      }
      h *= 1099511628211n;
    }
    if (b.side === "black") h ^= 0xdeadbeefn;
    return h;
  }

  function orderMoves(b, moves) {
    return moves.slice().sort((m1, m2) => moveScore(b, m2) - moveScore(b, m1));
  }

  function moveScore(b, m) {
    let s = 0;
    const victim = R.at(b, m.tx, m.ty);
    if (victim) {
      s += 10000 + (VALUE[victim.kind] || 0) * 10;
      const attacker = R.at(b, m.fx, m.fy);
      if (attacker) s -= VALUE[attacker.kind] || 0;
    }
    if (rootBest && rootBest.fx === m.fx && rootBest.fy === m.fy && rootBest.tx === m.tx && rootBest.ty === m.ty) s += 50000;
    return s;
  }

  function quiesce(b, alpha, beta, ply) {
    nodes++;
    if ((nodes & 1023) === 0 && Date.now() > deadline) out = true;
    if (out) return 0;
    const side = b.side;
    const stand = evaluate(b, side);
    let a = alpha;
    if (stand >= beta) return stand;
    if (stand > a) a = stand;
    if (ply > 30) return stand;

    const caps = R.legal(b, side).filter((m) => R.at(b, m.tx, m.ty));
    if (!caps.length) return stand;
    caps.sort((m1, m2) => {
      const v1 = (VALUE[R.at(b, m1.tx, m1.ty).kind] || 0) * 10 - (VALUE[R.at(b, m1.fx, m1.fy).kind] || 0);
      const v2 = (VALUE[R.at(b, m2.tx, m2.ty).kind] || 0) * 10 - (VALUE[R.at(b, m2.fx, m2.fy).kind] || 0);
      return v2 - v1;
    });

    for (const m of caps) {
      const info = R.apply(b, m);
      const score = -quiesce(b, -beta, -a, ply + 1);
      R.undo(b, m, info);
      if (out) return stand;
      if (score > a) a = score;
      if (a >= beta) break;
    }
    return a;
  }

  function negamax(b, depth, alpha, beta, ply) {
    nodes++;
    if ((nodes & 1023) === 0 && Date.now() > deadline) out = true;
    if (out) return 0;
    if (ply > 60) return evaluate(b, b.side);

    const side = b.side;
    const key = hash(b);
    const hit = table.get(key);
    if (hit && hit.depth >= depth) {
      if (hit.flag === 0) return hit.score;
      if (hit.flag === 1 && hit.score >= beta) return hit.score;
      if (hit.flag === 2 && hit.score <= alpha) return hit.score;
    }

    if (depth <= 0) return quiesce(b, alpha, beta, ply);

    const moves = orderMoves(b, R.legal(b, side));
    if (!moves.length) return -MATE + ply;

    let best = -INF;
    let bestMove = null;
    const original = alpha;
    let a = alpha;

    for (const m of moves) {
      const info = R.apply(b, m);
      const score = -negamax(b, depth - 1, -beta, -a, ply + 1);
      R.undo(b, m, info);
      if (out) return 0;
      if (score > best) {
        best = score;
        bestMove = m;
      }
      if (score > a) a = score;
      if (a >= beta) break;
    }

    const flag = best <= original ? 2 : best >= beta ? 1 : 0;
    table.set(key, { depth, score: best, flag, move: bestMove });
    return best;
  }

  function search(b, maxDepth, timeLimit) {
    nodes = 0;
    out = false;
    rootBest = null;
    table.clear();
    deadline = Date.now() + timeLimit * 1000;

    let best = null;
    let score = 0;
    let done = 0;

    for (let d = 1; d <= maxDepth; d++) {
      const rootMoves = orderMoves(b, R.legal(b, b.side));
      if (!rootMoves.length) break;

      let alpha = -INF;
      const beta = INF;
      let localBest = null;
      let localScore = -INF;

      for (const m of rootMoves) {
        const info = R.apply(b, m);
        const s = -negamax(b, d - 1, -beta, -alpha, 1);
        R.undo(b, m, info);
        if (out) break;
        if (s > localScore) {
          localScore = s;
          localBest = m;
        }
        if (s > alpha) alpha = s;
      }

      if (localBest && !out) {
        best = localBest;
        score = localScore;
        done = d;
        rootBest = localBest;
      }
      if (out || Math.abs(score) > MATE - 100) break;
    }

    return best ? { move: best, score, depth: done, nodes } : null;
  }

  return { search };
}

function emptyBoard() {
  return { cells: new Array(90).fill(null), side: "red" };
}
function put(b, x, y, side, kind) {
  b.cells[y * 9 + x] = { side, kind };
}
function iccs(sq) {
  return String.fromCharCode(97 + sq.tx) + sq.ty;
}

// 测试 1：红车吃黑方无保护车
{
  const b = emptyBoard();
  put(b, 4, 0, "red", "k");
  put(b, 4, 9, "black", "k");
  put(b, 0, 5, "red", "r");
  put(b, 4, 5, "black", "r");
  b.side = "red";

  const searcher = makeSearcher();
  const res = searcher.search(b, 4, 1.0);
  const got = res ? iccs(res.move) : "none";
  const ok = res && res.move.fx === 0 && res.move.fy === 5 && res.move.tx === 4 && res.move.ty === 5;
  console.log(`吃子测试: ${got} → ${ok ? "✅ 命中吃车" : "❌ 未吃车"} (score ${res ? res.score : "-"}, depth ${res ? res.depth : "-"})`);
}

// 测试 2：自对弈 24 回合，检查合法性、崩溃、记法
{
  const b = R.parseFEN(R.START);
  const searcher = makeSearcher();
  const history = [];
  let illegal = 0;
  let empty = 0;

  for (let i = 0; i < 24; i++) {
    const legalSet = R.legal(b, b.side);
    if (!legalSet.length) {
      empty++;
      break;
    }
    const res = searcher.search(b, 3, 0.8);
    if (!res) {
      empty++;
      break;
    }
    const key = `${res.move.fx},${res.move.fy},${res.move.tx},${res.move.ty}`;
    const found = legalSet.some((m) => `${m.fx},${m.fy},${m.tx},${m.ty}` === key);
    if (!found) illegal++;

    const text = R.notation(b, res.move);
    history.push(text);
    R.apply(b, res.move);
  }

  console.log(`自对弈 24 步: ${history.length} 步, 非法 ${illegal}, 中断 ${empty}`);
  console.log("前 8 步:", history.slice(0, 8).join(" "));
  console.log(illegal === 0 && history.length === 24 ? "✅ 全程合法" : "❌ 存在非法着法");
}

// 测试 3：将死局面识别
{
  const b = emptyBoard();
  put(b, 4, 0, "red", "k");
  put(b, 4, 9, "black", "k");
  put(b, 0, 8, "red", "r");
  put(b, 8, 8, "red", "r");
  b.side = "red";

  const searcher = makeSearcher();
  const started = Date.now();
  const res = searcher.search(b, 6, 3.0);
  const ms = Date.now() - started;
  console.log(
    res
      ? `双车局面: ${iccs(res.move)} 记法=${R.notation(b, res.move)} score=${res.score} depth=${res.depth} nodes=${res.nodes} ${ms}ms`
      : "双车局面: 无着法"
  );
  if (res && res.score > 90000) console.log("✅ 找到杀棋序列");
}
