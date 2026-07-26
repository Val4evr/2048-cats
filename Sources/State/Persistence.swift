import Foundation

// MARK: - Persisted value shapes
//
// Everything the store keeps between launches lives here. Values are stored as
// JSON blobs under stable string keys inside an injectable `UserDefaults`
// instance (never `.standard` in tests).

/// Power-up charges in a shape that round-trips cleanly through JSON.
///
/// `[PowerUpKind: Int]` would encode as a flat key/value array (enum keys are
/// not `CodingKeyRepresentable`), so the on-disk format uses explicit fields.
struct ChargeRecord: Codable, Equatable {
    var undo: Int
    var kill: Int
    var nuke: Int

    init(undo: Int = 0, kill: Int = 0, nuke: Int = 0) {
        self.undo = undo
        self.kill = kill
        self.nuke = nuke
    }

    init(_ dictionary: [PowerUpKind: Int]) {
        self.init(undo: dictionary[.undo] ?? 0,
                  kill: dictionary[.kill] ?? 0,
                  nuke: dictionary[.nuke] ?? 0)
    }

    var dictionary: [PowerUpKind: Int] {
        [.undo: undo, .kill: kill, .nuke: nuke]
    }

    /// Clamps every charge into `0...cap` (defensive against injected launch args).
    func clamped(to cap: Int) -> ChargeRecord {
        ChargeRecord(undo: min(max(undo, 0), cap),
                     kill: min(max(kill, 0), cap),
                     nuke: min(max(nuke, 0), cap))
    }
}

/// Per-game flags that must survive a relaunch so "once per game" counters stay honest.
///
/// `winCounted` / `lossCounted` are deliberately NOT part of the undo snapshot:
/// undoing the winning move and winning again must not award a second win.
struct GameFlags: Codable, Equatable {
    var hasMoved: Bool
    var winCounted: Bool
    var lossCounted: Bool

    init(hasMoved: Bool = false, winCounted: Bool = false, lossCounted: Bool = false) {
        self.hasMoved = hasMoved
        self.winCounted = winCounted
        self.lossCounted = lossCounted
    }
}

// MARK: - Storage

/// Thin, testable wrapper over `UserDefaults` holding every key the game persists.
struct Persistence {
    enum Key {
        static let engine = "cats2048.engine"
        static let charges = "cats2048.charges"
        static let best = "cats2048.best"
        static let stats = "cats2048.stats"
        static let flags = "cats2048.gameFlags"
        static let musicVolume = "cats2048.musicVolume"
        static let soundVolume = "cats2048.soundVolume"
        static let undoSnapshot = "cats2048.undoSnapshot"

        static let all: [String] = [engine, charges, best, stats, flags, musicVolume, soundVolume, undoSnapshot]
    }

    static let defaultMusicVolume: Double = 0.5
    static let defaultSoundVolume: Double = 0.7

    let defaults: UserDefaults

    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    // MARK: Generic codable access

    func load<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? decoder.decode(T.self, from: data)
    }

    func store<T: Encodable>(_ value: T, forKey key: String) {
        guard let data = try? encoder.encode(value) else { return }
        defaults.set(data, forKey: key)
    }

    // MARK: Typed accessors

    /// True when a previously played game is on disk (fresh install → false).
    var hasSavedGame: Bool {
        defaults.data(forKey: Key.engine) != nil
    }

    var engine: GameEngine? {
        load(GameEngine.self, forKey: Key.engine)
    }

    func setEngine(_ engine: GameEngine) {
        store(engine, forKey: Key.engine)
    }

    var charges: ChargeRecord? {
        load(ChargeRecord.self, forKey: Key.charges)
    }

    func setCharges(_ charges: ChargeRecord) {
        store(charges, forKey: Key.charges)
    }

    var stats: Stats? {
        load(Stats.self, forKey: Key.stats)
    }

    func setStats(_ stats: Stats) {
        store(stats, forKey: Key.stats)
    }

    var flags: GameFlags? {
        load(GameFlags.self, forKey: Key.flags)
    }

    func setFlags(_ flags: GameFlags) {
        store(flags, forKey: Key.flags)
    }

    var best: Int {
        defaults.integer(forKey: Key.best)
    }

    func setBest(_ best: Int) {
        defaults.set(best, forKey: Key.best)
    }

    var musicVolume: Double {
        (defaults.object(forKey: Key.musicVolume) as? Double) ?? Persistence.defaultMusicVolume
    }

    func setMusicVolume(_ value: Double) {
        defaults.set(value, forKey: Key.musicVolume)
    }

    var soundVolume: Double {
        (defaults.object(forKey: Key.soundVolume) as? Double) ?? Persistence.defaultSoundVolume
    }

    func setSoundVolume(_ value: Double) {
        defaults.set(value, forKey: Key.soundVolume)
    }

    // MARK: Bulk operations

    /// Removes every key this app owns (used by `--uitest-reset`).
    func clearAll() {
        for key in Key.all { defaults.removeObject(forKey: key) }
    }

    /// Removes only the in-progress game (board, charges, per-game flags); keeps best + stats + volumes.
    func clearGameState() {
        defaults.removeObject(forKey: Key.engine)
        defaults.removeObject(forKey: Key.charges)
        defaults.removeObject(forKey: Key.flags)
        defaults.removeObject(forKey: Key.undoSnapshot)
    }

    // MARK: Undo snapshot (board + charges as they were before the last action)

    struct UndoSnapshotRecord: Codable {
        var engine: GameEngine
        var charges: ChargeRecord
    }

    func undoSnapshot() -> UndoSnapshotRecord? {
        load(UndoSnapshotRecord.self, forKey: Key.undoSnapshot)
    }

    func setUndoSnapshot(_ record: UndoSnapshotRecord?) {
        if let record { store(record, forKey: Key.undoSnapshot) }
        else { defaults.removeObject(forKey: Key.undoSnapshot) }
    }
}
