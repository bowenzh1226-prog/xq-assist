import Foundation

enum Side: Int {
    case red = 0
    case black = 1

    var opposite: Side { self == .red ? .black : .red }
    var forward: Int { self == .red ? 1 : -1 }
}

enum PieceKind: Int, CaseIterable {
    case king = 0
    case advisor
    case elephant
    case horse
    case rook
    case cannon
    case pawn

    var value: Int {
        switch self {
        case .king: return 0
        case .advisor: return 120
        case .elephant: return 120
        case .horse: return 280
        case .rook: return 600
        case .cannon: return 290
        case .pawn: return 30
        }
    }

    var fenChar: Character {
        switch self {
        case .king: return "k"
        case .advisor: return "a"
        case .elephant: return "b"
        case .horse: return "n"
        case .rook: return "r"
        case .cannon: return "c"
        case .pawn: return "p"
        }
    }

    init?(fenChar c: Character) {
        switch c {
        case "k": self = .king
        case "a": self = .advisor
        case "b": self = .elephant
        case "n": self = .horse
        case "r": self = .rook
        case "c": self = .cannon
        case "p": self = .pawn
        default: return nil
        }
    }

    var redName: String {
        switch self {
        case .king: return "帅"
        case .advisor: return "仕"
        case .elephant: return "相"
        case .horse: return "马"
        case .rook: return "车"
        case .cannon: return "炮"
        case .pawn: return "兵"
        }
    }

    var blackName: String {
        switch self {
        case .king: return "将"
        case .advisor: return "士"
        case .elephant: return "象"
        case .horse: return "马"
        case .rook: return "车"
        case .cannon: return "炮"
        case .pawn: return "卒"
        }
    }

    func name(_ side: Side) -> String { side == .red ? redName : blackName }
}

struct Piece {
    let side: Side
    let kind: PieceKind

    var fen: Character {
        let c = kind.fenChar
        return side == .red ? Character(String(c).uppercased()) : c
    }
}

struct Square: Hashable {
    let x: Int
    let y: Int

    var valid: Bool { (0...8).contains(x) && (0...9).contains(y) }

    var iccs: String {
        let file = Character(UnicodeScalar(UInt8(97 + x)))
        return "\(file)\(y)"
    }

    static func fromICCS(_ s: String) -> Square? {
        let chars = Array(s)
        guard chars.count == 2,
              let ascii = chars[0].asciiValue,
              let rank = Int(String(chars[1]))
        else { return nil }
        let x = Int(ascii) - 97
        let sq = Square(x: x, y: rank)
        return sq.valid ? sq : nil
    }
}

struct Move: Hashable {
    let from: Square
    let to: Square

    var iccs: String { from.iccs + to.iccs }
}

struct Board {
    private(set) var cells: [Piece?]
    var sideToMove: Side

    static let startFEN = "rnbakabnr/9/1c5c1/p1p1p1p1p/9/9/P1P1P1P1P/1C5C1/9/RNBAKABNR w - - 0 1"

    init() {
        cells = Array(repeating: nil, count: 90)
        sideToMove = .red
    }

    func piece(at sq: Square) -> Piece? {
        guard sq.valid else { return nil }
        return cells[sq.y * 9 + sq.x]
    }

    mutating func set(_ p: Piece?, at sq: Square) {
        guard sq.valid else { return }
        cells[sq.y * 9 + sq.x] = p
    }

    mutating func make(_ mv: Move) -> Piece? {
        let captured = piece(at: mv.to)
        set(piece(at: mv.from), at: mv.to)
        set(nil, at: mv.from)
        sideToMove = sideToMove.opposite
        return captured
    }

    mutating func unmake(_ mv: Move, captured: Piece?) {
        set(piece(at: mv.to), at: mv.from)
        set(captured, at: mv.to)
        sideToMove = sideToMove.opposite
    }

    static func fromFEN(_ fen: String) -> Board? {
        var board = Board()
        let parts = fen.split(separator: " ")
        guard let rowText = parts.first else { return nil }
        let rows = rowText.split(separator: "/", omittingEmptySubsequences: false)
        guard rows.count == 10 else { return nil }

        for (i, row) in rows.enumerated() {
            let y = 9 - i
            var x = 0
            for ch in row {
                if let digit = ch.wholeNumberValue {
                    x += digit
                } else {
                    guard let kind = PieceKind(fenChar: Character(ch.lowercased())),
                          x < 9 else { return nil }
                    let side: Side = ch.isUppercase ? .red : .black
                    board.cells[y * 9 + x] = Piece(side: side, kind: kind)
                    x += 1
                }
            }
            guard x == 9 else { return nil }
        }

        if parts.count > 1 {
            board.sideToMove = parts[1] == "b" ? .black : .red
        }
        return board
    }

    func toFEN() -> String {
        var rows: [String] = []
        for y in stride(from: 9, through: 0, by: -1) {
            var line = ""
            var empty = 0
            for x in 0...8 {
                if let p = cells[y * 9 + x] {
                    if empty > 0 { line += "\(empty)"; empty = 0 }
                    line.append(p.fen)
                } else {
                    empty += 1
                }
            }
            if empty > 0 { line += "\(empty)" }
            rows.append(line)
        }
        let stm = sideToMove == .red ? "w" : "b"
        return rows.joined(separator: "/") + " \(stm) - - 0 1"
    }
}

func onBoard(_ x: Int, _ y: Int) -> Bool {
    (0...8).contains(x) && (0...9).contains(y)
}

func inPalace(_ sq: Square, _ side: Side) -> Bool {
    guard (3...5).contains(sq.x) else { return false }
    return side == .red ? (0...2).contains(sq.y) : (7...9).contains(sq.y)
}

func crossedRiver(_ sq: Square, _ side: Side) -> Bool {
    side == .red ? sq.y >= 5 : sq.y <= 4
}

func onOwnHalf(_ sq: Square, _ side: Side) -> Bool {
    side == .red ? sq.y <= 4 : sq.y >= 5
}
