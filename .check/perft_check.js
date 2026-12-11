// perft：按标准节点数验证走法生成（初始局面）
// 标准值: d1=44, d2=1920, d3=79666
const R = require("./rules_check.js");

function perft(b, depth) {
  if (depth === 0) return 1;
  const moves = R.legal(b, b.side);
  if (depth === 1) return moves.length;

  let total = 0;
  for (const m of moves) {
    const info = R.apply(b, m);
    total += perft(b, depth - 1);
    R.undo(b, m, info);
  }
  return total;
}

const EXPECTED = { 1: 44, 2: 1920, 3: 79666 };

const start = R.parseFEN(R.START);
for (const depth of [1, 2, 3]) {
  const t0 = Date.now();
  const nodes = perft(start, depth);
  const ms = Date.now() - t0;
  const ok = nodes === EXPECTED[depth];
  console.log(
    `perft(${depth}) = ${nodes}  期望 ${EXPECTED[depth]}  ${ok ? "✅" : "❌"}  ${ms}ms`
  );
}
