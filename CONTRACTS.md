# 2048 Cats! — Build Contracts

Single Xcode app target `Cats2048` (all files internal visibility, no modules). Swift 5 mode, iOS 18, SwiftUI, portrait iPhone only. Generated via xcodegen from `project.yml` (do not touch).

**Already written (read, never modify):** `Sources/Core/CoreTypes.swift` (all shared types: Tile, Coord, MoveDirection, TileChange, MergeEvent, MoveResult, PowerUpResult, Stats, DisplayTile, GameEvent, LaunchConfig, RandomSource/SeededRNG/SystemRNG), `Sources/Core/Theme.swift` (colors, fonts, art names, BoardMetrics, ParchmentButtonStyle, `artImage(_:)`), `project.yml`.

**Hard rules for every agent:**
- Touch ONLY the files you own. Do not create extra files without listing them in your final report.
- Never run xcodegen / xcodebuild / simctl — the integrator owns the simulator and build.
- You MAY syntax-check with `xcrun swiftc -parse <your files>` (parse only; full typecheck won't work in isolation).
- Swift 5 language mode. No new dependencies, no SPM packages.
- UI text/copy exactly as specified below.

## Game rules (authoritative)
5×5 board. Swipe slides all tiles; equal adjacent tiles merge once per move, resolved from the swipe side: `[2,2,2,2,2]` swiped right → `[_,_,2,4,4]`. Merges add created value to score. Spawn after every move that changed the board: 90% value 2 / 10% value 4, uniformly over empty cells. No move → no spawn, no counters. Win = first 2048 created (once per game, keep playing). Game over = no empty cells and no adjacent equal pair.

Power-ups (cap 9 each, start 0): merge **creating** a 64 → +1 undo charge; 128 → +1 kill; 256 → +1 nuke (every such merge counts, also past the first). Undo = one-level snapshot revert of board+score+charges (snapshot taken before each move, includes charges BEFORE earning, so undo reverts earned charges — no farming). Undo works on game-over overlay. Kill = targeting mode, tap tile to destroy. Nuke = destroy ALL tiles of the current lowest value. If a power-up empties the board → immediately spawn one fresh tile.

## File ownership & APIs

### ENGINE agent — owns `Sources/Engine/GameEngine.swift`, `Tests/UnitTests/EngineTests.swift`
```swift
struct GameEngine: Codable {
    static let size = 5
    private(set) var tiles: [Tile]        // invariant: unique coords, values powers of 2
    private(set) var score: Int
    private(set) var hasWon: Bool         // set once at first 2048
    // also persists an internal nextID counter (Codable)

    init(tiles: [Tile], score: Int, hasWon: Bool, nextID: TileID)
    static func newGame(rng: inout any RandomSource) -> GameEngine   // two starter tiles
    /// nil if nothing moved. Applies changes, merges, score, spawn.
    mutating func move(_ direction: MoveDirection, rng: inout any RandomSource) -> MoveResult?
    /// Kill power-up target. nil if id unknown. Spawns iff board emptied.
    mutating func removeTile(id: TileID, rng: inout any RandomSource) -> PowerUpResult?
    /// Nuke: removes all tiles with the minimum value on board. nil if board empty.
    mutating func nuke(rng: inout any RandomSource) -> PowerUpResult?
    var isGameOver: Bool { get }
    var maxValue: Int { get }             // 0 if empty
    func tile(at coord: Coord) -> Tile?
    var boardValues: [Int] { get }        // 25 values row-major, 0 = empty
    /// Deterministic construction from injected 25-value board (for LaunchConfig). ids assigned row-major.
    init(boardValues: [Int], score: Int, hasWon: Bool)
}
```
Determinism: spawn picks `emptyCells` sorted row-major, index = `rng.next(upperBound: count)`; value = `rng.next(upperBound: 10) == 0 ? 4 : 2` (position drawn BEFORE value). `newGame` spawns two tiles the same way. Move semantics for MoveResult: `changes` contains every tile whose coord changed OR that got consumed (with `mergedInto` set and `to` = merge cell); `merges` contains the created tiles (fresh ids); a tile that doesn't move and isn't consumed appears in neither. Merge resolution: traverse each line starting from the swipe side.
Tests (must all pass): merge-once rule incl. `[2,2,2,2,2]`→right→`[_,_,2,4,4]` (both value layout and scoreDelta 8 — two merges each creating a 4); `[4,4,8,8,_]`→left→`[8,16,_,_,_]`; no-op swipe returns nil and changes nothing; spawn only in empty cells + 90/10 distribution over many seeded draws; game-over detection (full board WITH an adjacent equal pair is NOT over); full board without pair IS over; isFirstWin fires exactly once; multi-merge score arithmetic; removeTile/nuke incl. empty-board respawn; nuke removes exactly all minimum-value tiles; ids stable (moving tile keeps id; merge result gets fresh id; ids never reused).

### GESTURE agent — owns `Sources/Engine/GestureInterpreter.swift`, `Tests/UnitTests/GestureInterpreterTests.swift`
Pure, UI-free re-anchoring interpreter:
```swift
struct GestureInterpreter {
    var threshold: CGFloat = 28
    /// If set, strokes beginning outside this rect are inert for their whole lifetime.
    mutating func began(at p: CGPoint, allowedRect: CGRect?)
    /// At most one commit per update; on commit re-anchors at p.
    mutating func changed(to p: CGPoint) -> MoveDirection?
    mutating func ended()
}
```
Commit when the dominant axis (|dx| >= |dy| → horizontal else vertical) of `p - anchor` strictly exceeds threshold; direction from that axis component's sign (screen coords: +x right, +y down). Re-anchor at current point after commit; same stroke can commit repeatedly.
Tests: right-then-up single stroke emits exactly `[.right, .up]`; wobbling diagonal (e.g. repeated +6,+5 steps) emits exactly one; sub-threshold drift emits nothing; stroke starting outside allowedRect emits nothing ever; long straight drag re-commits (e.g. 3× threshold in steps → up to 3 commits of same direction); ended() then new began works fresh.

### STORE agent — owns `Sources/State/GameStore.swift`, `Sources/State/Persistence.swift`, `Tests/UnitTests/GameStoreTests.swift`
`@MainActor final class GameStore: ObservableObject` — the single source of truth wiring engine → display. Public surface (UI compiles against exactly this):
```swift
@Published private(set) var displayTiles: [DisplayTile]
@Published private(set) var displayScore: Int        // ticks toward real score
@Published private(set) var best: Int
@Published private(set) var charges: [PowerUpKind: Int]
@Published private(set) var stats: Stats
@Published private(set) var isGameOverShown: Bool    // set ~0.5s after detection
@Published private(set) var isWinBannerShown: Bool
@Published private(set) var isTargeting: Bool
@Published private(set) var hasMovedThisGame: Bool   // title crossfade
@Published var musicVolume: Double                   // 0...1, persisted, applied to AudioManager
@Published var soundVolume: Double
let events = PassthroughSubject<GameEvent, Never>()
var boardStateString: String                          // engine.boardValues joined "," (committed state)
var boardValues: [Int]

init(defaults: UserDefaults = .standard, launchConfig: LaunchConfig? = nil)
@discardableResult func handleSwipe(_ d: MoveDirection) -> Bool  // false if dropped (queue cap 3, targeting, dialogs don't call this)
func newGame()                                        // sweep + fresh board (stats.gamesStarted += 1)
func undo()                                           // no-op at 0 charges; works on game-over overlay
func toggleTargeting()                                // kill button; no-op at 0 charges
func cancelTargeting()
func killTile(id: TileID)                             // only in targeting; consumes charge
func nuke()                                           // no-op at 0 charges
func dismissWinBanner()
func clearProgress()                                  // fresh board+score+charges, keep best+stats (gamesStarted += 1)
func clearStats()                                     // zero stats AND best; keep current board/score/charges
func previewSound()                                   // slider release sample
func saveNow()
```
Behavior contract:
- **Move pipeline:** `handleSwipe` → if targeting or game-over-shown or pending animations >= 3 → return false. Snapshot (engine, charges) BEFORE move. `engine.move` → nil → emit `.invalidMove(d)`, play thud, return true (it consumed the gesture). Else: persist immediately (commit-time save), update stats (totalMoves+1, totalMerges+=merges, highestTile), award charges for merges creating 64/128/256 (cap 9, emit `.chargeEarned` per award), enqueue MoveResult for the animation driver, return true.
- **Animation driver** (sequential, per queued MoveResult): (1) `withAnimation(.easeOut(duration: 0.11))` move displayTiles per `changes`; (2) after ~110ms remove consumed tiles, insert merge result tiles with `popTrigger += 1` staggered ~30ms apart, emit `.scoreParticle` per merge + `.merged`, tick displayScore up over ~0.25s, update best live (emit `.newBest` first time score passes best), play merge sound; (3) after ~80ms insert spawned tile `isNew: true`, play spawn sound; (4) if isFirstWin → `.win` + isWinBannerShown (stats.gamesWon+1 at commit time); (5) if engine.isGameOver → after 0.5s isGameOverShown = true (stats.gamesLost+1 once per game, at detection).
- displayTiles must end every drain identical to engine.tiles (same ids/values/coords).
- **Undo:** restores engine+charges from snapshot, re-syncs displayTiles (no slide animation; simple crossfade ok), clears game-over/win overlays shown state, stats.undoUses+1, one-level (a second undo without a new move is a no-op).
- **Kill:** killTile → engine.removeTile, charge-1, stats.killUses+1, emit `.tileKilled`, exit targeting, animate removal + possible respawn. Swipes disabled while targeting (handleSwipe returns false).
- **Nuke:** engine.nuke, charge-1, stats.nukeUses+1, emit `.nukeBlast(removed)`, animate simultaneous pops + possible respawn.
- **Persistence** (UserDefaults JSON, keys in Persistence.swift): engine, charges, best, stats, volumes(music 0.5, sound 0.7 defaults), hasMovedThisGame. Restore on init; fresh install → newGame (gamesStarted+1). LaunchConfig: resetDefaults wipes first; board/score/best/charges/seed injected (seeded rng used for ALL subsequent spawns when seed given).
- Audio: store calls `AudioManager.shared.play(...)` / sets volumes / `startMusic()` on init (skip when launchConfig.disableAudio).
- Tests: undo restores board+score+charges exactly (incl. reverting an earned charge — undo-farming prevention); win counted once across the whole game (also after undo of the winning move then re-win — gamesWon stays 1: track `winCounted` in persisted per-game state); queue cap: 6 synchronous handleSwipe → exactly 3 accepted (use injected board where every direction moves); kill/nuke empty-board respawn; clearProgress keeps best+stats; clearStats zeroes stats+best keeps board; persistence round-trip via a fresh GameStore on a scratch UserDefaults suite (never .standard in tests).

### UI-MAIN agent — owns `Sources/UI/MainView.swift`, `Sources/UI/BoardView.swift`, `Sources/UI/BannerView.swift`, `Sources/UI/HUDViews.swift`, `Sources/UI/Effects.swift`, `Sources/UI/Haptics.swift`
Main screen layout top-to-bottom (all on parchment bg `PaperBackground` from UI-PAGES): BannerView (loaf image + app-rendered title text crossfading "Swipe to merge!" → "2048 Cats!" on `hasMovedThisGame`, id `title_text`); Score/Best parchment cards (labels SCORE/BEST, numbers `score_value`/`best_value`, golden shine shimmer on `.newBest`); power-up row (3 cards: image icon, label Undo/Kill/Nuke, golden circular count badge top-right id `badge_undo` etc. with label = count; dormant look at 0 = desaturated/opacity 0.5, no press feedback; badge bounce + sparkle on `.chargeEarned`; Kill card highlighted while `isTargeting`); BoardView; bottom row New Game / Stats / Settings buttons (`btn_newgame`, `btn_stats`, `btn_settings`, ParchmentButtonStyle).
BoardView: rounded parchment panel, 25 rounded empty cells; tiles = ZStack of `TileView(displayTile)` positioned via `BoardMetrics.cellCenter`, `.animation` handled by store's withAnimation. TileView: cat image `artImage(Theme.artCat(forValue:))` (fallback: rounded rect in `Theme.catColor` + value) with white number pill bottom edge; accessibility id `tile_\(row)_\(col)_\(value)` (update as coords/values change); merge pop spring scale on popTrigger; isNew scale-fade-in. Hidden accessibility element id `board_state`, label = `store.boardStateString`, must update after each commit.
Gesture: DragGesture(minimumDistance: 0) on the board panel area ONLY, driving GestureInterpreter (allowedRect = board frame), commits → `store.handleSwipe`. Invalid move: `.invalidMove` event → whole-board offset nudge ~8pt toward direction with bounce.
Targeting mode: board dimmed overlay, tiles wiggle (small repeating rotation), tap tile → `store.killTile(id:)`, tap elsewhere on board / Kill button → cancel. Swipes suppressed by store.
Effects.swift: floating "+N" particle rising from merge cell; dust puff on `.tileKilled`; nuke white flash + screen shake; sparkle on charge earn. Keep them lightweight (no particles systems beyond a few Views).
Haptics.swift: light impact on merge, rigid on invalid, success on win, .selection on button press — UIFeedbackGenerator wrapped, safe on simulator.
Game-over overlay (over board, appears via isGameOverShown, id `gameover_overlay`): dim + blur, "Game Over" serif, buttons New Game (`btn_gameover_newgame`) and Undo (`btn_gameover_undo`, only if charges > 0). Win banner (id `win_banner`): "You made 2048!" celebration card, auto-dismiss ~3s + tap (`dismissWinBanner`). New-game sweep: on `.newGameSwept` animate old tiles flying off + starters popping (store re-syncs displayTiles; UI transition `.scale.combined(with: .opacity)` acceptable).
MainView integrates `CatOverlayView()` topmost with `.allowsHitTesting(false)` unless `CatOverlaySettings.disabled`.

### UI-PAGES agent — owns `Sources/UI/PaperBackground.swift`, `Sources/UI/Dialogs.swift`, `Sources/UI/StatsView.swift`, `Sources/UI/SettingsView.swift`, `Sources/UI/Navigation.swift`
PaperBackground: full-screen `artImage(Theme.artPaperBackground)` scaledToFill (fallback Theme.paperBase) + vector thin double-line frame (Theme.gold/ink, inset ~12/16pt, safe-area aware) + delicate corner flourishes (small Path curls) + a few small botanical accents along edges. Subtle.
Navigation.swift: `enum AppScreen { case game, stats, settings }`, `@Published var screen` lives HERE in `final class Nav: ObservableObject` — MainView switches screens with a gentle crossfade; also `enum AppDialog { case newGame, clearStats }` presented via `Nav.dialog: AppDialog?`.
Dialogs.swift: reusable `ParchmentDialog` — scale-and-fade in over dimmed blurred background. New Game dialog: title "Start a new game?", note "Your current board and score will be lost.", buttons Cancel (`dialog_cancel`) / New Game (`dialog_confirm`). Clear Stats dialog: title "Clear all stats?", note "Scores, game history, and power-up totals will be permanently reset. Your current board will remain.", buttons Cancel / Clear Stats (same ids). Double-tap safe (confirm once).
StatsView ("Your Stats", id `stats_page`): rows Games started, Games won, Games lost, Win rate (percent, 0% when no games), Best score, Highest tile, Total moves, Total merges, Undo uses, Kill uses, Nuke uses — values with ids `stat_games_started`, `stat_games_won`, `stat_games_lost`, `stat_win_rate`, `stat_best_score`, `stat_highest_tile`, `stat_total_moves`, `stat_total_merges`, `stat_undo_uses`, `stat_kill_uses`, `stat_nuke_uses`. Back button `btn_back`.
SettingsView (id `settings_page`): Music + Sounds sliders (`slider_music`, `slider_sounds`) with live % labels (`label_music_pct`, `label_sounds_pct`), on release → store volume + `store.previewSound()`; "Clear Game Progress" button `btn_clear_progress` (immediate, no dialog); "Clear Stats" button `btn_clear_stats` (opens Clear Stats dialog); Back `btn_back`.
All pages sit on PaperBackground, serif styling, ParchmentButtonStyle.

### AUDIO agent — owns `Scripts/generate_audio.py`, `Sources/Audio/AudioManager.swift`, and generated `Resources/Audio/*.wav`
Python 3 stdlib ONLY (wave/math/struct — no numpy). Synthesize soft, gentle 44.1kHz 16-bit WAVs: `music_loop.wav` (~24s ambient loop, quiet layered sine pads, seamless), `sfx_swipe.wav` (soft whoosh), `sfx_merge.wav` (warm marimba-ish blip), `sfx_spawn.wav` (tiny pluck), `sfx_charge.wav` (soft chime sparkle), `sfx_powerup.wav`, `sfx_thud.wav` (soft low thud), `sfx_kill.wav` (dusty pop), `sfx_nuke.wav` (soft boom + shimmer), `sfx_win.wav` (little arpeggio), `sfx_gameover.wav` (gentle descending), `sfx_button.wav` (tick). RUN the script to produce the files. Everything subtle — low amplitudes, short fades, no clipping.
```swift
@MainActor final class AudioManager {
    static let shared = AudioManager()
    var enabled: Bool                      // false under --uitest-silent
    var musicVolume: Double { didSet }     // applied live
    var soundVolume: Double { didSet }
    func startMusic()
    enum Sfx: String, CaseIterable { case swipe, merge, spawn, charge, powerup, thud, kill, nuke, win, gameover, button }
    func play(_ sfx: Sfx)                  // pooled AVAudioPlayers, overlapping ok
    func playSample()                      // merge sound at current volume
}
```
Must never crash if files missing (guard + no-op). AVAudioSession ambient category.

### CAT3D agent — owns `Sources/CatOverlay/CatOverlayView.swift`, `Sources/CatOverlay/CatScene.swift`
```swift
enum CatOverlaySettings { static var disabled = false }   // set from launch args by integrator
struct CatOverlayView: View                                // transparent SceneKit overlay, full screen
enum CatOverlay { @MainActor static func notifyMerge() }   // triggers a little hop
```
SceneKit, transparent background, orthographic camera looking straight down. ONE tiny cat from primitives only (spheres/capsules/boxes), flat matte soft grey-beige palette, ~40–50pt on screen, soft blob shadow (flattened dark ellipse, low opacity), NO textures/PBR/real shadows. Wanders the full screen slowly with smooth turning toward walk direction + slight body bob; occasionally sits and grooms (simple head/paw motion); hops on notifyMerge. `.allowsHitTesting(false)`, never intercepts touches. Bulletproof: wrap scene setup so any failure → EmptyView; keep node count tiny; pause animations when app backgrounded. Simplicity is the bar — fewer parts over more.

### ART agents — own `Resources/Art/*.png` (see per-agent assignment in prompt)
Generate with: `codex exec --skip-git-repo-check --sandbox workspace-write "<prompt>"` (cwd = repo). Ask codex to save PNG to the exact path. One consistent hand-painted storybook style: soft watercolor/gouache, warm aged-paper palette, clean shapes, NO text in any image (critical — titles/numbers are rendered by the app). View every result with the Read tool, judge, regenerate misses (different wording) up to 3 tries. Post-process with sips only if needed (resize to spec).
Specs:
- `paper_bg.png` 1024×1536: aged paper texture, subtle stains/fibers, tiny delicate botanical ornaments scattered near (not at) the edges; must look fine when cropped ~20% on the sides; NO frame lines (app draws them), no text.
- `banner_loaf.png` ~1536×1024 transparent background: one absurdly LONG bread-loaf-shaped cat, bread colored, cute face + little paws at the LEFT end, tiny green sprout on head, tail at RIGHT end; small olive-branch sprigs flanking below/left+right, two tiny hearts floating; loaf spans nearly full width, vertically centered, generous clear space ON the loaf body for app-rendered title text; NO text.
- `cat_2.png`…`cat_2048.png` 1024×1024 full-bleed square portraits, each a distinct dominant bg color (match Theme.catColor hues): 2 sweet grey kitten (soft grey), 4 cheerful fluffy orange cat (warm orange), 8 white kitten on pink, 16 potato-loaf cat (tan), 32 black hacker cat in neon hoodie (dark navy + neon accents), 64 pirate cat (brown, hat + eye patch), 128 wizard cat (indigo, hat + stars), 256 elegant forest-spirit cat with leafy mane (green), 512 royal cat with crown (crimson + gold), 1024 angel cat (pale sky, wings + halo), 2048 glowing cosmic cat (deep violet, stars/nebula glow). Same painting style, face clearly visible, bottom ~15% uncluttered (number pill overlays there), NO text/numbers.
- `icon_undo.png`, `icon_kill.png`, `icon_nuke.png` 1024×1024 transparent: purple magic wand with sparkle; sniper rifle (cartoonish, non-graphic); cute cartoon rocket. Storybook style, NO text.
- `app_icon.png` 1024×1024 full-bleed, NO transparency: the loaf cat face-on on warm parchment, charming icon composition, NO text.

## Integration notes (integrator only)
- App entry `Sources/App/Cats2048App.swift`: parse LaunchConfig, wipe defaults if reset, set CatOverlaySettings/AudioManager.enabled, build GameStore + Nav as StateObjects, root = MainView on PaperBackground.
- app_icon.png → Resources/Assets.xcassets/AppIcon.appiconset.
- XCUITests come in the TEST phase (owned separately).
