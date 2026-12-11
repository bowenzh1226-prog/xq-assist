import Foundation

enum Perft {
    static let expected: [Int: Int] = [1: 44, 2: 1920, 3: 79_666]

    static func count(_ board: inout Board, depth: Int) -> Int {
        if depth == 0 { return 1 }
        let moves = board.legalMoves(for: board.sideToMove)
        if depth == 1 { return moves.count }

        var total = 0
        for mv in moves {
            let captured = board.make(mv)
            total += count(&board, depth: depth - 1)
            board.unmake(mv, captured: captured)
        }
        return total
    }

    static func run(maxDepth: Int = 3) -> (values: [Int], ok: Bool, milliseconds: Int) {
        guard var board = Board.fromFEN(Board.startFEN) else {
            return ([], false, 0)
        }
        let started = Date()
        var values: [Int] = []
        var ok = true
        for depth in 1...maxDepth {
            let nodes = count(&board, depth: depth)
            values.append(nodes)
            if let want = expected[depth], want != nodes { ok = false }
        }
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        return (values, ok, ms)
    }
}
