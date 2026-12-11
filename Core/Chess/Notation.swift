import Foundation

enum ChineseNotation {
    private static let redDigits = ["一", "二", "三", "四", "五", "六", "七", "八", "九"]
    private static let blackDigits = ["1", "2", "3", "4", "5", "6", "7", "8", "9"]

    static func number(_ n: Int, _ side: Side) -> String {
        let idx = max(0, min(8, n - 1))
        return side == .red ? redDigits[idx] : blackDigits[idx]
    }

    static func fileLabel(_ sq: Square, _ side: Side) -> String {
        let n = side == .red ? 9 - sq.x : sq.x + 1
        return number(n, side)
    }

    static func render(_ mv: Move, _ board: Board) -> String {
        guard let p = board.piece(at: mv.from) else { return mv.iccs }
        let name = p.kind.name(p.side)

        let sameFile: [Square] = (0...9).compactMap { y in
            let sq = Square(x: mv.from.x, y: y)
            guard let q = board.piece(at: sq), q.side == p.side, q.kind == p.kind else { return nil }
            return sq
        }

        var head: String
        if sameFile.count >= 2 && p.kind != .king {
            let sorted = sameFile.sorted { p.side == .red ? $0.y > $1.y : $0.y < $1.y }
            let idx = sorted.firstIndex(of: mv.from) ?? 0
            if sorted.count == 2 {
                head = idx == 0 ? "前" : "后"
            } else if sorted.count == 3 {
                head = ["前", "中", "后"][min(idx, 2)]
            } else {
                head = ["前", "二", "三", "后"][min(idx, 3)]
            }
        } else {
            head = fileLabel(mv.from, p.side)
        }

        if mv.to.y == mv.from.y {
            return name + head + "平" + fileLabel(mv.to, p.side)
        }

        let isForward = p.side == .red ? mv.to.y > mv.from.y : mv.to.y < mv.from.y
        let action = isForward ? "进" : "退"

        if p.kind == .horse || p.kind == .advisor || p.kind == .elephant {
            return name + head + action + fileLabel(mv.to, p.side)
        }

        return name + head + action + number(abs(mv.to.y - mv.from.y), p.side)
    }
}
