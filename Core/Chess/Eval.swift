import Foundation

enum Evaluation {
    static func positional(_ p: Piece, _ sq: Square) -> Int {
        let advance = p.side == .red ? sq.y : 9 - sq.y
        switch p.kind {
        case .pawn:
            return advance * 4 + (crossedRiver(sq, p.side) ? 12 : 0)
        case .horse:
            return (sq.x == 4 ? 8 : 0) + advance / 3
        case .cannon:
            return (sq.x == 4 || sq.y == 4) ? 6 : 0
        case .rook:
            return advance / 4 + (advance >= 8 ? 25 : 0)
        default:
            return 0
        }
    }

    static func kingMobility(_ b: Board, _ side: Side) -> Int {
        guard let king = b.kingSquare(side) else { return 0 }
        var count = 0
        for (dx, dy) in [(0, 1), (0, -1), (1, 0), (-1, 0)] {
            let to = Square(x: king.x + dx, y: king.y + dy)
            guard to.valid, inPalace(to, side) else { continue }
            if let q = b.piece(at: to), q.side == side { continue }
            count += 1
        }
        return count
    }

    static func evaluate(_ b: Board) -> Int {
        evaluate(b, for: b.sideToMove)
    }

    static func evaluate(_ b: Board, for side: Side) -> Int {
        var score = 0
        for y in 0...9 {
            for x in 0...8 {
                let sq = Square(x: x, y: y)
                guard let p = b.piece(at: sq) else { continue }
                let v = p.kind.value + positional(p, sq)
                score += p.side == side ? v : -v
            }
        }

        let opponent = side.opposite
        score += (3 - kingMobility(b, opponent)) * 15
        score -= (3 - kingMobility(b, side)) * 15
        return score
    }
}
