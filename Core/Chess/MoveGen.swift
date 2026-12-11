import Foundation

extension Board {
    func occupied(_ sq: Square) -> Bool { piece(at: sq) != nil }

    func kingSquare(_ side: Side) -> Square? {
        for y in 0...9 {
            for x in 0...8 {
                let sq = Square(x: x, y: y)
                if let p = piece(at: sq), p.side == side, p.kind == .king { return sq }
            }
        }
        return nil
    }

    private func clearPath(_ a: Square, _ b: Square) -> Bool {
        if a.x == b.x {
            let lo = min(a.y, b.y), hi = max(a.y, b.y)
            if hi - lo < 2 { return true }
            for y in (lo + 1)..<hi where occupied(Square(x: a.x, y: y)) { return false }
            return true
        }
        if a.y == b.y {
            let lo = min(a.x, b.x), hi = max(a.x, b.x)
            if hi - lo < 2 { return true }
            for x in (lo + 1)..<hi where occupied(Square(x: x, y: a.y)) { return false }
            return true
        }
        return false
    }

    private func countBetween(_ a: Square, _ b: Square) -> Int {
        guard a.x == b.x || a.y == b.y else { return -1 }
        var count = 0
        if a.x == b.x {
            let lo = min(a.y, b.y), hi = max(a.y, b.y)
            if hi - lo < 2 { return 0 }
            for y in (lo + 1)..<hi where occupied(Square(x: a.x, y: y)) { count += 1 }
        } else {
            let lo = min(a.x, b.x), hi = max(a.x, b.x)
            if hi - lo < 2 { return 0 }
            for x in (lo + 1)..<hi where occupied(Square(x: x, y: a.y)) { count += 1 }
        }
        return count
    }

    func attacks(from: Square, piece p: Piece, target: Square) -> Bool {
        let dx = target.x - from.x
        let dy = target.y - from.y

        switch p.kind {
        case .king:
            return abs(dx) + abs(dy) == 1 && inPalace(target, p.side)
        case .advisor:
            return abs(dx) == 1 && abs(dy) == 1 && inPalace(target, p.side)
        case .elephant:
            guard abs(dx) == 2, abs(dy) == 2, onOwnHalf(target, p.side) else { return false }
            return !occupied(Square(x: from.x + dx / 2, y: from.y + dy / 2))
        case .horse:
            guard (abs(dx) == 1 && abs(dy) == 2) || (abs(dx) == 2 && abs(dy) == 1) else { return false }
            let leg: Square
            if abs(dx) == 1 {
                leg = Square(x: from.x, y: from.y + (dy > 0 ? 1 : -1))
            } else {
                leg = Square(x: from.x + (dx > 0 ? 1 : -1), y: from.y)
            }
            return !occupied(leg)
        case .rook:
            return (dx == 0 || dy == 0) && clearPath(from, target)
        case .cannon:
            return (dx == 0 || dy == 0) && countBetween(from, target) == 1
        case .pawn:
            if dx == 0 && dy == p.side.forward { return true }
            return crossedRiver(from, p.side) && abs(dx) == 1 && dy == 0
        }
    }

    func attacked(_ sq: Square, by side: Side) -> Bool {
        for y in 0...9 {
            for x in 0...8 {
                let from = Square(x: x, y: y)
                guard let p = piece(at: from), p.side == side else { continue }
                if attacks(from: from, piece: p, target: sq) { return true }
            }
        }
        return false
    }

    func kingsFace() -> Bool {
        guard let rk = kingSquare(.red), let bk = kingSquare(.black), rk.x == bk.x else { return false }
        let lo = min(rk.y, bk.y), hi = max(rk.y, bk.y)
        for y in (lo + 1)..<hi where occupied(Square(x: rk.x, y: y)) { return false }
        return true
    }

    func inCheck(_ side: Side) -> Bool {
        guard let k = kingSquare(side) else { return true }
        if kingsFace() { return true }
        return attacked(k, by: side.opposite)
    }

    func generateMoves(for side: Side) -> [Move] {
        var moves: [Move] = []
        moves.reserveCapacity(48)

        for y in 0...9 {
            for x in 0...8 {
                let from = Square(x: x, y: y)
                guard let p = piece(at: from), p.side == side else { continue }

                switch p.kind {
                case .king:
                    for (dx, dy) in [(0, 1), (0, -1), (1, 0), (-1, 0)] {
                        let to = Square(x: from.x + dx, y: from.y + dy)
                        guard to.valid, inPalace(to, side) else { continue }
                        if let q = piece(at: to), q.side == side { continue }
                        moves.append(Move(from: from, to: to))
                    }
                case .advisor:
                    for (dx, dy) in [(1, 1), (1, -1), (-1, 1), (-1, -1)] {
                        let to = Square(x: from.x + dx, y: from.y + dy)
                        guard to.valid, inPalace(to, side) else { continue }
                        if let q = piece(at: to), q.side == side { continue }
                        moves.append(Move(from: from, to: to))
                    }
                case .elephant:
                    for (dx, dy) in [(2, 2), (2, -2), (-2, 2), (-2, -2)] {
                        let eye = Square(x: from.x + dx / 2, y: from.y + dy / 2)
                        guard !occupied(eye) else { continue }
                        let to = Square(x: from.x + dx, y: from.y + dy)
                        guard to.valid, onOwnHalf(to, side) else { continue }
                        if let q = piece(at: to), q.side == side { continue }
                        moves.append(Move(from: from, to: to))
                    }
                case .horse:
                    let jumps: [(Int, Int, Int, Int)] = [
                        (0, 1, 1, 2), (0, 1, -1, 2),
                        (0, -1, 1, -2), (0, -1, -1, -2),
                        (1, 0, 2, 1), (1, 0, 2, -1),
                        (-1, 0, -2, 1), (-1, 0, -2, -1)
                    ]
                    for (lx, ly, mx, my) in jumps {
                        let leg = Square(x: from.x + lx, y: from.y + ly)
                        guard !occupied(leg) else { continue }
                        let to = Square(x: from.x + mx, y: from.y + my)
                        guard to.valid else { continue }
                        if let q = piece(at: to), q.side == side { continue }
                        moves.append(Move(from: from, to: to))
                    }
                case .rook, .cannon:
                    let isCannon = p.kind == .cannon
                    for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                        var cx = from.x + dx
                        var cy = from.y + dy
                        var screenFound = false
                        while onBoard(cx, cy) {
                            let to = Square(x: cx, y: cy)
                            if let q = piece(at: to) {
                                if isCannon {
                                    if screenFound {
                                        if q.side != side { moves.append(Move(from: from, to: to)) }
                                        break
                                    }
                                    screenFound = true
                                } else {
                                    if q.side != side { moves.append(Move(from: from, to: to)) }
                                    break
                                }
                            } else if !isCannon || !screenFound {
                                moves.append(Move(from: from, to: to))
                            }
                            cx += dx
                            cy += dy
                        }
                    }
                case .pawn:
                    let fwd = Square(x: from.x, y: from.y + side.forward)
                    if fwd.valid {
                        if let q = piece(at: fwd) {
                            if q.side != side { moves.append(Move(from: from, to: fwd)) }
                        } else {
                            moves.append(Move(from: from, to: fwd))
                        }
                    }
                    if crossedRiver(from, side) {
                        for dx in [-1, 1] {
                            let to = Square(x: from.x + dx, y: from.y)
                            guard to.valid else { continue }
                            if let q = piece(at: to), q.side == side { continue }
                            moves.append(Move(from: from, to: to))
                        }
                    }
                }
            }
        }
        return moves
    }

    func legalMoves(for side: Side) -> [Move] {
        var out: [Move] = []
        for mv in generateMoves(for: side) {
            var test = self
            _ = test.make(mv)
            if !test.inCheck(side) { out.append(mv) }
        }
        return out
    }
}
