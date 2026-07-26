import Foundation
import CoreGraphics

// MARK: - Shared core types. OWNED BY INTEGRATOR — do not modify without contract change.

typealias TileID = Int

enum MoveDirection: String, CaseIterable, Codable {
    case up, down, left, right
}

struct Coord: Hashable, Codable {
    var row: Int
    var col: Int

    init(_ row: Int, _ col: Int) {
        self.row = row
        self.col = col
    }
}

struct Tile: Identifiable, Hashable, Codable {
    let id: TileID
    var value: Int
    var coord: Coord
}

enum PowerUpKind: String, CaseIterable, Codable {
    case undo, kill, nuke
}

// MARK: - Injectable RNG

protocol RandomSource {
    /// Uniform integer in 0..<upperBound. upperBound must be >= 1.
    mutating func next(upperBound: Int) -> Int
}

/// Deterministic SplitMix64-based RNG for tests and launch-arg injection.
struct SeededRNG: RandomSource, Codable {
    private var state: UInt64

    init(seed: UInt64) { self.state = seed }

    mutating func next(upperBound: Int) -> Int {
        precondition(upperBound >= 1)
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z ^= z >> 31
        return Int(z % UInt64(upperBound))
    }
}

struct SystemRNG: RandomSource {
    mutating func next(upperBound: Int) -> Int {
        Int.random(in: 0..<upperBound)
    }
}

// MARK: - Move results (explicit transitions; UI must animate from these, never re-derive)

struct TileChange: Hashable {
    let id: TileID
    let from: Coord
    let to: Coord
    /// If this tile was consumed by a merge, the id of the newly created merge-result tile.
    let mergedInto: TileID?
}

struct MergeEvent: Hashable {
    /// Newly created tile (next value up), positioned at the merge cell.
    let resultTile: Tile
    /// The two consumed tile ids.
    let consumed: [TileID]
}

struct MoveResult {
    let direction: MoveDirection
    /// Every tile that moved (including tiles that slid into a merge).
    let changes: [TileChange]
    let merges: [MergeEvent]
    /// Tile spawned after the move (nil never happens for a legal move, but kept optional for safety).
    let spawned: Tile?
    let scoreDelta: Int
    /// True when this move created the game's first 2048 tile.
    let isFirstWin: Bool
}

struct PowerUpResult {
    /// Tiles destroyed by the power-up.
    let removed: [Tile]
    /// If the board was emptied, a fresh tile spawned immediately (anti-softlock).
    let spawned: Tile?
}

// MARK: - Stats

struct Stats: Codable, Equatable {
    var gamesStarted = 0
    var gamesWon = 0
    var gamesLost = 0
    var highestTile = 0
    var totalMoves = 0
    var totalMerges = 0
    var undoUses = 0
    var killUses = 0
    var nukeUses = 0

    var winRate: Double {
        gamesStarted > 0 ? Double(gamesWon) / Double(gamesStarted) : 0
    }
}

// MARK: - Display model (UI renders ONLY from these; GameStore drives them from MoveResults)

struct DisplayTile: Identifiable, Equatable {
    let id: TileID
    var value: Int
    var coord: Coord
    /// True on the frame the tile is inserted after a spawn; UI applies scale-and-fade-in.
    var isNew: Bool
    /// Incremented when the tile should play a merge pop (1.0 -> 1.15 -> 1.0 spring).
    var popTrigger: Int
}

/// Transient one-shot effects. GameStore publishes; UI/audio react.
enum GameEvent: Equatable {
    case invalidMove(MoveDirection)          // board bump + thud
    case scoreParticle(amount: Int, at: Coord)
    case chargeEarned(PowerUpKind)           // badge bounce + sparkle + chime
    case tileKilled(Tile)                    // dust puff at tile coord
    case nukeBlast([Tile])                   // flash + screen shake + simultaneous pops
    case newBest                             // golden shine on Best card
    case win                                 // win banner celebration
    case newGameSwept                        // old tiles swept away, starters popped in
    case merged                              // any merge happened (3D cat hop hook)
}

// MARK: - Launch configuration for UI tests

struct LaunchConfig {
    var resetDefaults = false
    var board: [Int]?          // 25 values, row-major, 0 = empty
    var seed: UInt64?
    var charges: (undo: Int, kill: Int, nuke: Int)?
    var score: Int?
    var best: Int?
    var disableCatOverlay = false
    var disableAudio = false

    /// Parses: --uitest-reset, --uitest-board v0,...,v24, --uitest-seed N,
    /// --uitest-charges u,k,n, --uitest-score N, --uitest-best N, --uitest-no-cat, --uitest-silent
    static func parse(_ args: [String]) -> LaunchConfig? {
        var config = LaunchConfig()
        var found = false
        var i = 0
        func intList(_ s: String) -> [Int] { s.split(separator: ",").compactMap { Int($0) } }
        while i < args.count {
            switch args[i] {
            case "--uitest-reset": config.resetDefaults = true; found = true
            case "--uitest-no-cat": config.disableCatOverlay = true; found = true
            case "--uitest-silent": config.disableAudio = true; found = true
            case "--uitest-board":
                if i + 1 < args.count {
                    let list = intList(args[i + 1])
                    if list.count == 25 { config.board = list; found = true }
                    i += 1
                }
            case "--uitest-seed":
                if i + 1 < args.count { config.seed = UInt64(args[i + 1]); found = true; i += 1 }
            case "--uitest-charges":
                if i + 1 < args.count {
                    let list = intList(args[i + 1])
                    if list.count == 3 { config.charges = (list[0], list[1], list[2]); found = true }
                    i += 1
                }
            case "--uitest-score":
                if i + 1 < args.count { config.score = Int(args[i + 1]); found = true; i += 1 }
            case "--uitest-best":
                if i + 1 < args.count { config.best = Int(args[i + 1]); found = true; i += 1 }
            default: break
            }
            i += 1
        }
        return found ? config : nil
    }
}
