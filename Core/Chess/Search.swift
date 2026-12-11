import Foundation

struct SearchResult {
    let move: Move
    let score: Int
    let depth: Int
    let nodes: Int
}

final class SearchEngine {
    static let mateScore = 100_000
    private static let infinity = 1_000_000

    private struct Entry {
        var depth: Int
        var score: Int
        var flag: Int
        var move: Move?
    }

    private var table: [UInt64: Entry] = [:]
    private var nodes = 0
    private var deadline = Date.distantFuture
    private var timedOut = false
    private var bestRoot: Move?

    func bestMove(_ board: Board, maxDepth: Int = 7, timeLimit: TimeInterval = 2.5) -> SearchResult? {
        guard !board.legalMoves(for: board.sideToMove).isEmpty else { return nil }

        table.removeAll(keepingCapacity: true)
        nodes = 0
        timedOut = false
        bestRoot = nil
        deadline = Date().addingTimeInterval(timeLimit)

        var work = board
        var bestScore = 0
        var bestMove: Move?
        var completed = 0

        for depth in 1...maxDepth {
            var alpha = -Self.infinity
            let beta = Self.infinity
            let found = rootSearch(&work, depth: depth, alpha: &alpha, beta: beta)
            if timedOut && found == nil { break }
            if let (mv, score) = found {
                bestMove = mv
                bestScore = score
                completed = depth
            }
            if abs(bestScore) > Self.mateScore - 100 { break }
            if timedOut { break }
        }

        guard let mv = bestMove else { return nil }
        return SearchResult(move: mv, score: bestScore, depth: completed, nodes: nodes)
    }

    private func rootSearch(_ b: inout Board, depth: Int, alpha: inout Int, beta: Int) -> (Move, Int)? {
        let side = b.sideToMove
        var moves = ordered(b, b.legalMoves(for: side))
        guard !moves.isEmpty else { return nil }

        if let hint = bestRoot, let idx = moves.firstIndex(of: hint) {
            moves.remove(at: idx)
            moves.insert(hint, at: 0)
        }

        var best = -Self.infinity
        var bestMove: Move?

        for mv in moves {
            var local = alpha
            let captured = b.make(mv)
            let score = -negamax(&b, depth: depth - 1, alpha: -beta, beta: -local, ply: 1)
            b.unmake(mv, captured: captured)

            if timedOut { return bestMove.map { ($0, best) } }

            if score > best {
                best = score
                bestMove = mv
            }
            if score > local { local = score }
            if local > alpha { alpha = local }
        }

        bestRoot = bestMove
        guard let move = bestMove else { return nil }
        return (move, best)
    }

    private func negamax(_ b: inout Board, depth: Int, alpha: Int, beta: Int, ply: Int) -> Int {
        nodes += 1
        if nodes & 2047 == 0, Date() > deadline {
            timedOut = true
            return 0
        }
        if timedOut { return 0 }
        if ply > 64 { return Evaluation.evaluate(b) }

        let side = b.sideToMove
        let key = hash(b)
        var alphaLocal = alpha

        if let e = table[key], e.depth >= depth {
            if e.flag == 0 { return e.score }
            if e.flag == 1 && e.score >= beta { return e.score }
            if e.flag == 2 && e.score <= alphaLocal { return e.score }
        }

        if b.inCheck(side) && depth <= 0 {
            if b.legalMoves(for: side).isEmpty { return -Self.mateScore + ply }
        }

        if depth <= 0 {
            return quiesce(&b, alpha: alphaLocal, beta: beta, ply: ply)
        }

        let moves = ordered(b, b.legalMoves(for: side))
        if moves.isEmpty {
            return -Self.mateScore + ply
        }

        var bestScore = -Self.infinity
        var bestMove: Move?
        let originalAlpha = alphaLocal

        for mv in moves {
            var local = alphaLocal
            let captured = b.make(mv)
            let score = -negamax(&b, depth: depth - 1, alpha: -beta, beta: -local, ply: ply + 1)
            b.unmake(mv, captured: captured)

            if timedOut { return 0 }

            if score > bestScore {
                bestScore = score
                bestMove = mv
            }
            if score > local { local = score }
            if local > alphaLocal { alphaLocal = local }
            if alphaLocal >= beta { break }
        }

        let flag = bestScore <= originalAlpha ? 2 : (bestScore >= beta ? 1 : 0)
        table[key] = Entry(depth: depth, score: bestScore, flag: flag, move: bestMove)
        return bestScore
    }

    private func quiesce(_ b: inout Board, alpha: Int, beta: Int, ply: Int) -> Int {
        nodes += 1
        if nodes & 2047 == 0, Date() > deadline {
            timedOut = true
            return 0
        }

        let side = b.sideToMove
        let stand = Evaluation.evaluate(b)
        var alphaLocal = alpha
        if stand >= beta { return stand }
        if stand > alphaLocal { alphaLocal = stand }
        if ply > 40 { return stand }

        var captures: [Move] = []
        for mv in b.legalMoves(for: side) {
            if b.piece(at: mv.to) != nil { captures.append(mv) }
        }
        guard !captures.isEmpty else { return stand }

        captures.sort { lhs, rhs in
            scoreCapture(b, lhs) > scoreCapture(b, rhs)
        }

        for mv in captures {
            var local = alphaLocal
            let captured = b.make(mv)
            let score = -quiesce(&b, alpha: -beta, beta: -local, ply: ply + 1)
            b.unmake(mv, captured: captured)
            if timedOut { return stand }
            if score > alphaLocal { alphaLocal = score }
            if alphaLocal >= beta { break }
        }
        return alphaLocal
    }

    private func ordered(_ b: Board, _ moves: [Move]) -> [Move] {
        moves.sorted { lhs, rhs in
            scoreMove(b, lhs) > scoreMove(b, rhs)
        }
    }

    private func scoreMove(_ b: Board, _ mv: Move) -> Int {
        var score = 0
        if let victim = b.piece(at: mv.to) {
            score += 10_000 + victim.kind.value * 10
            if let attacker = b.piece(at: mv.from) {
                score -= attacker.kind.value
            }
        }
        if mv == bestRoot { score += 50_000 }
        return score
    }

    private func scoreCapture(_ b: Board, _ mv: Move) -> Int {
        guard let victim = b.piece(at: mv.to) else { return 0 }
        let attacker = b.piece(at: mv.from)?.kind.value ?? 0
        return victim.kind.value * 10 - attacker
    }

    private func hash(_ b: Board) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for i in 0..<90 {
            let raw = b.cells[i]
            if let p = raw {
                let code = UInt64(p.side.rawValue * 7 + p.kind.rawValue + 1 + (i &* 31))
                h ^= code &* 0x100000001b3
            }
            h = h &* 0x100000001b3
        }
        if b.sideToMove == .black { h ^= 0xdeadbeef }
        return h
    }
}
