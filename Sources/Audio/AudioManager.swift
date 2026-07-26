import AVFoundation
import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Pool of interchangeable players for one sound, so overlapping merges/spawns
/// never cut each other off.  All players share the same decoded `Data`.
/// Deliberately not `@MainActor`: building one means reading a file and
/// preparing decoders, which warm-up does on a background task before handing
/// the finished pool over. Every *use* still happens on the main actor, via
/// `AudioManager`, which is where the pool lives.
private final class SfxPool {
    private let players: [AVAudioPlayer]
    private var next = 0

    init?(url: URL, voices: Int) {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        var made: [AVAudioPlayer] = []
        made.reserveCapacity(voices)
        for _ in 0..<max(1, voices) {
            guard let p = try? AVAudioPlayer(data: data, fileTypeHint: AVFileType.wav.rawValue) else { break }
            p.numberOfLoops = 0
            p.prepareToPlay()
            made.append(p)
        }
        guard !made.isEmpty else { return nil }
        players = made
    }

    /// Plays on the first idle voice; if every voice is busy, steals the
    /// oldest one (round-robin) so a burst still sounds.
    func play(volume: Float) {
        var chosen: AVAudioPlayer?
        for p in players where !p.isPlaying {
            chosen = p
            break
        }
        let player = chosen ?? players[next % players.count]
        next = (next + 1) % players.count
        player.volume = volume
        player.currentTime = 0
        player.play()
    }

    func stopAll() {
        for p in players where p.isPlaying {
            p.stop()
            p.currentTime = 0
        }
    }

    func setVolume(_ volume: Float) {
        for p in players where p.isPlaying { p.volume = volume }
    }
}

/// Every sound in the game goes through here.  Deliberately forgiving: if the
/// audio files are missing, the session refuses to activate, or a player fails
/// to build, every call quietly becomes a no-op instead of trapping.
@MainActor
final class AudioManager {
    static let shared = AudioManager()

    enum Sfx: String, CaseIterable {
        case swipe, merge, spawn, charge, powerup, thud, kill, nuke, win, gameover, button

        /// File name in the bundle (without extension).
        var resourceName: String { "sfx_" + rawValue }

        /// How many can overlap. Merges stagger in threes, so they get the most.
        var voices: Int {
            switch self {
            case .merge: return 6
            case .spawn, .swipe, .button, .charge: return 4
            default: return 2
            }
        }
    }

    // MARK: - Public state

    /// Master switch. `false` (e.g. under `--uitest-silent`) stops everything
    /// and turns every call into a no-op.
    var enabled: Bool = true {
        didSet {
            guard enabled != oldValue else { return }
            if enabled {
                if musicRequested { startMusic() }
            } else {
                stopAll()
            }
        }
    }

    /// 0...1, applied live to the looping bed.
    var musicVolume: Double = 0.5 {
        didSet {
            musicVolume = Self.clamp(musicVolume)
            guard musicVolume != oldValue else { return }
            applyMusicVolume()
        }
    }

    /// 0...1, applied live to one-shots (including any already sounding).
    var soundVolume: Double = 0.7 {
        didSet {
            soundVolume = Self.clamp(soundVolume)
            guard soundVolume != oldValue else { return }
            let v = Float(soundVolume)
            for pool in pools.values { pool.setVolume(v) }
        }
    }

    // MARK: - Private state

    private var musicPlayer: AVAudioPlayer?
    private var musicRequested = false
    private var musicLoading = false               // player is being built off-main
    private var pools: [Sfx: SfxPool] = [:]
    private var unavailable: Set<String> = []      // files we already failed to find/load
    private var sessionConfigured = false
    private var observersInstalled = false
    private var didWarmUp = false

    private static let musicResourceName = "music_loop"
    private static let musicFadeIn: TimeInterval = 1.6
    private static let silenceThreshold = 0.004

    private init() {}

    // MARK: - Music

    /// Starts (or restarts) the ambient loop. Safe to call repeatedly.
    func startMusic() {
        musicRequested = true
        guard enabled else { return }
        installObserversIfNeeded()
        // Sound effects have nothing to do with the music volume, so warm them
        // up even when the bed is muted.
        warmUpIfNeeded()
        // A silent loop still burns battery — remember the request and start
        // the moment the volume comes back up.
        guard musicVolume > Self.silenceThreshold else { return }

        guard let player = musicPlayer else {
            loadMusicPlayer()                  // async; calls back in here when ready
            return
        }
        configureSessionIfNeeded()
        if !player.isPlaying {
            player.volume = 0
            if player.play() {
                player.setVolume(Float(musicVolume), fadeDuration: Self.musicFadeIn)
            }
        } else {
            player.setVolume(Float(musicVolume), fadeDuration: 0.2)
        }
    }

    /// Reads and prepares the multi-megabyte loop off the main thread — it is
    /// far too slow to sit on the launch path — then re-enters `startMusic()`.
    private func loadMusicPlayer() {
        guard !musicLoading,
              !unavailable.contains(Self.musicResourceName),
              let url = Self.resourceURL(Self.musicResourceName)
        else { return }
        musicLoading = true
        Task.detached(priority: .userInitiated) { [weak self] in
            let player = AudioManager.makeMusicPlayer(url)
            await self?.adoptMusicPlayer(player)
        }
    }

    private nonisolated static func makeMusicPlayer(_ url: URL) -> AVAudioPlayer? {
        guard let player = try? AVAudioPlayer(contentsOf: url, fileTypeHint: AVFileType.wav.rawValue) else {
            return nil
        }
        player.numberOfLoops = -1              // the file loops seamlessly by construction
        player.volume = 0
        player.prepareToPlay()
        return player
    }

    private func adoptMusicPlayer(_ player: AVAudioPlayer?) {
        musicLoading = false
        guard let player else {
            unavailable.insert(Self.musicResourceName)   // don't retry a broken file
            return
        }
        musicPlayer = player
        if musicRequested, enabled { startMusic() }
    }

    /// Stops the loop but remembers that music is wanted, so `startMusic()`
    /// (or re-enabling audio) brings it back.
    func stopMusic() {
        musicPlayer?.stop()
        musicPlayer?.currentTime = 0
    }

    private func applyMusicVolume() {
        if musicVolume <= Self.silenceThreshold {
            musicPlayer?.volume = 0
            musicPlayer?.pause()
        } else if let player = musicPlayer, player.isPlaying {
            player.volume = Float(musicVolume)
        } else if musicRequested {
            startMusic()                       // was paused/never started at 0
        }
    }

    // MARK: - Sound effects

    func play(_ sfx: Sfx) {
        guard enabled, soundVolume > Self.silenceThreshold else { return }
        configureSessionIfNeeded()
        guard let pool = pool(for: sfx) else { return }
        pool.play(volume: Float(soundVolume))
    }

    /// The settings-slider preview: the merge blip at the current volume.
    func playSample() {
        play(.merge)
    }

    /// Silences everything immediately (audio disabled, teardown).
    func stopAll() {
        stopMusic()
        for pool in pools.values { pool.stopAll() }
    }

    private func pool(for sfx: Sfx) -> SfxPool? {
        if let existing = pools[sfx] { return existing }
        let name = sfx.resourceName
        guard !unavailable.contains(name), let url = Self.resourceURL(name) else {
            unavailable.insert(name)
            return nil
        }
        guard let pool = SfxPool(url: url, voices: sfx.voices) else {
            unavailable.insert(name)
            return nil
        }
        pools[sfx] = pool
        return pool
    }

    /// Builds every pool once, off the launch path and off the main thread, so
    /// the first tap of each sound doesn't hitch while its file is read.
    /// `pool(for:)` stays as the lazy fallback for anything played meanwhile.
    private func warmUpIfNeeded() {
        guard !didWarmUp else { return }
        didWarmUp = true
        // userInitiated (matches the music loader): at .utility a contended
        // launch can leave gameplay racing the warm-up into the lazy main-actor
        // path. Warm likely-first sounds first; the per-file MainActor hop
        // already lets frames through, so no extra yield is needed.
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self, let shouldActivate = await self.beginWarmUp() else { return }
            if shouldActivate { AudioManager.activateSessionOffMain() }
            let order: [AudioManager.Sfx] = [.swipe, .merge, .spawn, .thud, .button,
                                             .charge, .powerup, .kill, .nuke, .win, .gameover]
            for sfx in order {
                let built = AudioManager.resourceURL(sfx.resourceName)
                    .flatMap { SfxPool(url: $0, voices: sfx.voices) }
                guard await self.storeWarmedPool(built, for: sfx) else { return }
            }
        }
    }

    /// Decides on the main actor and claims the session flag, but never blocks
    /// there: the caller activates the session off-main when told to.
    /// `nil` = audio went away; otherwise "should the caller activate?".
    private func beginWarmUp() -> Bool? {
        guard enabled else { didWarmUp = false; return nil }
        // Session activation is claimed here regardless of volumes (pools are
        // warmed regardless too), so the later main-actor
        // configureSessionIfNeeded() calls become cheap no-ops.
        guard !sessionConfigured else { return false }
        sessionConfigured = true
        installObserversIfNeeded()
        return true
    }

    /// AVAudioSession activation can block for tens of ms; the warm-up path
    /// runs it off the main thread. (`play()`'s synchronous path still uses
    /// configureSessionIfNeeded on the main actor as a lazy fallback.)
    private nonisolated static func activateSessionOffMain() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true, options: [])
        #endif
    }

    /// Stores one warmed pool; `false` when audio was disabled mid-flight, which
    /// also re-arms the warm-up so re-enabling builds the rest.
    private func storeWarmedPool(_ pool: SfxPool?, for sfx: Sfx) -> Bool {
        guard enabled else { didWarmUp = false; return false }
        if let pool {
            if pools[sfx] == nil { pools[sfx] = pool }   // never replace a live one
        } else {
            unavailable.insert(sfx.resourceName)
        }
        return true
    }

    // MARK: - Session

    private func configureSessionIfNeeded() {
        guard !sessionConfigured else { return }
        sessionConfigured = true
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        // Ambient: respects the ringer switch and never stops the user's music.
        try? session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true, options: [])
        #endif
        installObserversIfNeeded()
    }

    private func installObserversIfNeeded() {
        guard !observersInstalled else { return }
        observersInstalled = true
        let center = NotificationCenter.default
        #if os(iOS)
        center.addObserver(forName: AVAudioSession.interruptionNotification,
                           object: nil, queue: .main) { note in
            MainActor.assumeIsolated { AudioManager.shared.handleInterruption(note) }
        }
        center.addObserver(forName: UIApplication.willEnterForegroundNotification,
                           object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AudioManager.shared.handleForeground() }
        }
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                           object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AudioManager.shared.handleBackground() }
        }
        #endif
    }

    #if os(iOS)
    private func handleInterruption(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            musicPlayer?.pause()
        case .ended:
            let optionsRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
            if options.contains(.shouldResume), musicRequested, enabled {
                // Reactivation can block for tens of ms — run it off-main,
                // then hop back for the (re-entrant) startMusic().
                Task.detached(priority: .userInitiated) { [weak self] in
                    AudioManager.activateSessionOffMain()
                    await self?.startMusic()
                }
            }
        @unknown default:
            break
        }
    }
    #endif

    private func handleForeground() {
        guard enabled, musicRequested else { return }
        #if os(iOS)
        Task.detached(priority: .userInitiated) { [weak self] in
            AudioManager.activateSessionOffMain()
            await self?.startMusic()
        }
        #else
        startMusic()
        #endif
    }

    private func handleBackground() {
        // The ambient category stops us anyway; make it explicit and tidy.
        musicPlayer?.pause()
        for pool in pools.values { pool.stopAll() }
    }

    // MARK: - Helpers

    private static func clamp(_ v: Double) -> Double {
        v.isFinite ? min(max(v, 0), 1) : 0
    }

    /// Loose WAVs land at the bundle root, but tolerate a folder reference too.
    private nonisolated static func resourceURL(_ name: String) -> URL? {
        let bundle = Bundle.main
        return bundle.url(forResource: name, withExtension: "wav")
            ?? bundle.url(forResource: name, withExtension: "wav", subdirectory: "Audio")
            ?? bundle.url(forResource: name, withExtension: "wav", subdirectory: "Resources/Audio")
    }
}
