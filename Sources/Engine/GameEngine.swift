import Foundation

/// Pure, deterministic model of the 5×5 "2048 Cats!" board.
///
/// The engine owns **all** game rules: sliding, merging, scoring, spawning, win detection,
/// game-over detection and the two board-clearing power-ups. It is a value type with no
/// dependency on UI or persistence; randomness is always injected through `RandomSource`
/// so every outcome is reproducible from a seed.
///
/// Invariants maintained at all times:
/// * every tile sits on a distinct coordinate inside `0..<size × 0..<size`
/// * `tiles` is kept sorted row-major (stable ordering for diffing and persistence)
/// * tile ids are unique for the lifetime of the game and are **never reused**
struct GameEngine: Codable {
    /// Board edge length.
    static let size = 5
    /// Creating a tile of this value wins the game (once per game; play continues).
    static let winningValue = 2048
    /// Probability denominator for the spawn value draw: `next(upperBound: 10) == 0 → 4`.
    static let spawnFourChanceDenominator = 10

    private(set) var tiles: [Tile]
    private(set) var score: Int
    /// Set once, the first time a 2048 tile is created. Persisted so the banner never repeats.
    private(set) var hasWon: Bool

    /// Monotonic id source. Persisted (Codable) so ids stay unique across app launches.
    private var nextID: TileID

    // MARK: - Construction

    /// Designated initializer.
    ///
    /// Defensive: tiles with out-of-range coordinates, non-positive values or duplicate
    /// coordinates (only possible from corrupted persisted state) are dropped, and `nextID`
    /// is raised above every surviving tile id so the "ids are never reused" invariant holds
    /// even for hand-built or restored states.
    init(tiles: [Tile], score: Int, hasWon: Bool, nextID: TileID) {
        let sanitized = GameEngine.sanitized(tiles)
        self.tiles = sanitized
        self.score = score
        self.hasWon = hasWon
        let highestID = sanitized.map(\.id).max()
        self.nextID = max(nextID, highestID.map { $0 + 1 } ?? 0)
    }

    /// Deterministic construction from an injected 25-value board (row-major, `0` = empty).
    /// Ids are assigned row-major starting at 0; shorter arrays are padded with empties,
    /// longer ones truncated.
    init(boardValues: [Int], score: Int, hasWon: Bool) {
        var built: [Tile] = []
        var id: TileID = 0
        for index in 0..<(GameEngine.size * GameEngine.size) {
            let value = index < boardValues.count ? boardValues[index] : 0
            guard value > 0 else { continue }
            let coord = Coord(index / GameEngine.size, index % GameEngine.size)
            built.append(Tile(id: id, value: value, coord: coord))
            id += 1
        }
        self.tiles = built
        self.score = score
        self.hasWon = hasWon
        self.nextID = id
    }

    /// Fresh game: empty board plus the two starter tiles, drawn from `rng`.
    static func newGame(rng: inout any RandomSource) -> GameEngine {
        var engine = GameEngine(tiles: [], score: 0, hasWon: false, nextID: 0)
        engine.spawnTile(rng: &rng)
        engine.spawnTile(rng: &rng)
        return engine
    }

    // MARK: - Queries

    /// True when the board is full and no orthogonally adjacent pair shares a value.
    var isGameOver: Bool {
        let values = boardValues
        guard !values.contains(0) else { return false }
        let n = GameEngine.size
        for row in 0..<n {
            for col in 0..<n {
                let value = values[row * n + col]
                if col + 1 < n, values[row * n + col + 1] == value { return false }
                if row + 1 < n, values[(row + 1) * n + col] == value { return false }
            }
        }
        return true
    }

    /// Highest tile value currently on the board; `0` when the board is empty.
    var maxValue: Int {
        tiles.map(\.value).max() ?? 0
    }

    func tile(at coord: Coord) -> Tile? {
        tiles.first { $0.coord == coord }
    }

    /// 25 values row-major, `0` = empty.
    var boardValues: [Int] {
        var values = [Int](repeating: 0, count: GameEngine.size * GameEngine.size)
        for tile in tiles {
            values[tile.coord.row * GameEngine.size + tile.coord.col] = tile.value
        }
        return values
    }

    // MARK: - Moves

    /// Slides and merges the whole board in `direction`.
    ///
    /// Returns `nil` when nothing moved and nothing merged — in that case the engine is left
    /// completely untouched (no score change, no spawn, no id consumed).
    ///
    /// Merge resolution walks every line **starting from the swipe side**, so
    /// `[2,2,2,2,2]` swiped right becomes `[_,_,2,4,4]`: each tile merges at most once per move.
    mutating func move(_ direction: MoveDirection, rng: inout any RandomSource) -> MoveResult? {
        var occupancy: [Coord: Tile] = [:]
        occupancy.reserveCapacity(tiles.count)
        for tile in tiles { occupancy[tile.coord] = tile }

        var resulting: [Tile] = []
        resulting.reserveCapacity(tiles.count)
        var changes: [TileChange] = []
        var merges: [MergeEvent] = []
        var scoreDelta = 0

        for lineIndex in 0..<GameEngine.size {
            let coords = GameEngine.lineCoords(lineIndex, direction: direction)
            // Tiles of this line, ordered from the swipe side inwards.
            let present = coords.compactMap { occupancy[$0] }

            var slot = 0
            var index = 0
            while index < present.count {
                let tile = present[index]
                let destination = coords[slot]

                if index + 1 < present.count, present[index + 1].value == tile.value {
                    // Merge the leading pair; both consumed tiles report the merge cell.
                    let partner = present[index + 1]
                    let mergedValue = tile.value * 2
                    let resultTile = Tile(id: makeID(), value: mergedValue, coord: destination)

                    changes.append(TileChange(id: tile.id,
                                              from: tile.coord,
                                              to: destination,
                                              mergedInto: resultTile.id))
                    changes.append(TileChange(id: partner.id,
                                              from: partner.coord,
                                              to: destination,
                                              mergedInto: resultTile.id))
                    merges.append(MergeEvent(resultTile: resultTile, consumed: [tile.id, partner.id]))
                    resulting.append(resultTile)
                    scoreDelta += mergedValue
                    index += 2
                } else {
                    if destination != tile.coord {
                        changes.append(TileChange(id: tile.id,
                                                  from: tile.coord,
                                                  to: destination,
                                                  mergedInto: nil))
                    }
                    resulting.append(Tile(id: tile.id, value: tile.value, coord: destination))
                    index += 1
                }
                slot += 1
            }
        }

        guard !changes.isEmpty || !merges.isEmpty else { return nil }

        tiles = resulting.sorted(by: GameEngine.rowMajorPrecedes)
        score += scoreDelta

        var isFirstWin = false
        if !hasWon, merges.contains(where: { $0.resultTile.value >= GameEngine.winningValue }) {
            hasWon = true
            isFirstWin = true
        }

        let spawned = spawnTile(rng: &rng)

        return MoveResult(direction: direction,
                          changes: changes,
                          merges: merges,
                          spawned: spawned,
                          scoreDelta: scoreDelta,
                          isFirstWin: isFirstWin)
    }

    // MARK: - Power-ups

    /// Kill power-up: destroys one tile. `nil` when `id` is not on the board.
    /// Spawns a fresh tile if (and only if) the board ended up empty.
    mutating func removeTile(id: TileID, rng: inout any RandomSource) -> PowerUpResult? {
        guard let index = tiles.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = tiles.remove(at: index)
        let spawned = tiles.isEmpty ? spawnTile(rng: &rng) : nil
        return PowerUpResult(removed: [removed], spawned: spawned)
    }

    /// Nuke power-up: destroys every tile holding the board's current minimum value.
    /// `nil` when the board is empty. Spawns a fresh tile if the board ended up empty.
    mutating func nuke(rng: inout any RandomSource) -> PowerUpResult? {
        guard let minimum = tiles.map(\.value).min() else { return nil }
        let removed = tiles.filter { $0.value == minimum }   // already row-major ordered
        tiles.removeAll { $0.value == minimum }
        let spawned = tiles.isEmpty ? spawnTile(rng: &rng) : nil
        return PowerUpResult(removed: removed, spawned: spawned)
    }

    // MARK: - Spawning

    /// Empty cells, row-major sorted (the canonical order the spawn index is drawn against).
    private var emptyCells: [Coord] {
        let occupied = Set(tiles.map(\.coord))
        var result: [Coord] = []
        result.reserveCapacity(GameEngine.size * GameEngine.size - occupied.count)
        for row in 0..<GameEngine.size {
            for col in 0..<GameEngine.size {
                let coord = Coord(row, col)
                if !occupied.contains(coord) { result.append(coord) }
            }
        }
        return result
    }

    /// Draws a spawn: **position first**, then value (90% → 2, 10% → 4).
    /// Returns `nil` when the board is full.
    @discardableResult
    private mutating func spawnTile(rng: inout any RandomSource) -> Tile? {
        let empties = emptyCells
        guard !empties.isEmpty else { return nil }
        let index = rng.next(upperBound: empties.count)
        let coord = empties[index]
        let value = rng.next(upperBound: GameEngine.spawnFourChanceDenominator) == 0 ? 4 : 2
        let tile = Tile(id: makeID(), value: value, coord: coord)
        tiles.append(tile)
        tiles.sort(by: GameEngine.rowMajorPrecedes)
        return tile
    }

    private mutating func makeID() -> TileID {
        defer { nextID += 1 }
        return nextID
    }

    // MARK: - Geometry helpers

    /// Coordinates of one line, ordered **from the swipe side inwards**.
    /// `lineIndex` is the row for horizontal swipes, the column for vertical ones.
    private static func lineCoords(_ lineIndex: Int, direction: MoveDirection) -> [Coord] {
        let n = size
        switch direction {
        case .left:  return (0..<n).map { Coord(lineIndex, $0) }
        case .right: return (0..<n).map { Coord(lineIndex, n - 1 - $0) }
        case .up:    return (0..<n).map { Coord($0, lineIndex) }
        case .down:  return (0..<n).map { Coord(n - 1 - $0, lineIndex) }
        }
    }

    private static func rowMajorPrecedes(_ lhs: Tile, _ rhs: Tile) -> Bool {
        lhs.coord.row != rhs.coord.row ? lhs.coord.row < rhs.coord.row : lhs.coord.col < rhs.coord.col
    }

    private static func sanitized(_ tiles: [Tile]) -> [Tile] {
        var seenCoords = Set<Coord>()
        var seenIDs = Set<TileID>()
        var result: [Tile] = []
        result.reserveCapacity(tiles.count)
        for tile in tiles.sorted(by: rowMajorPrecedes) {
            // Membership is tested for BOTH sets before either is mutated: a
            // short-circuiting insert would record the coord of a tile that is
            // then rejected for a duplicate id, shadowing a later valid tile.
            guard tile.value > 0,
                  (0..<size).contains(tile.coord.row),
                  (0..<size).contains(tile.coord.col),
                  !seenCoords.contains(tile.coord),
                  !seenIDs.contains(tile.id)
            else { continue }
            seenCoords.insert(tile.coord)
            seenIDs.insert(tile.id)
            result.append(tile)
        }
        return result
    }

    // MARK: - Codable (explicit: the private id counter must round-trip)

    private enum CodingKeys: String, CodingKey {
        case tiles, score, hasWon, nextID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let tiles = try container.decodeIfPresent([Tile].self, forKey: .tiles) ?? []
        let score = try container.decodeIfPresent(Int.self, forKey: .score) ?? 0
        let hasWon = try container.decodeIfPresent(Bool.self, forKey: .hasWon) ?? false
        let nextID = try container.decodeIfPresent(TileID.self, forKey: .nextID) ?? 0
        self.init(tiles: tiles, score: score, hasWon: hasWon, nextID: nextID)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(tiles, forKey: .tiles)
        try container.encode(score, forKey: .score)
        try container.encode(hasWon, forKey: .hasWon)
        try container.encode(nextID, forKey: .nextID)
    }
}
