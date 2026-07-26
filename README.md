# 2048 Cats!

A hand-painted storybook 2048 variant on a 5×5 board, built natively in SwiftUI for iOS.
Tiles are cat portraits (2 = sweet grey kitten … 2048 = glowing cosmic cat), power-ups are
earned by play, and a tiny 3D SceneKit cat wanders the page.

## Build & run

```sh
xcodegen generate
xcodebuild -project Cats2048.xcodeproj -scheme Cats2048 \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro' build
xcrun simctl install booted build/Build/Products/Debug-iphonesimulator/Cats2048.app
xcrun simctl launch booted dev.valprok.cats2048
```

Requires Xcode 26+, an iOS 18+ simulator, and xcodegen. Simulator builds need no signing.

## Tests

```sh
# Engine + gesture-interpreter + store unit tests (106 tests)
xcodebuild ... -only-testing:Cats2048Tests test
# E2E XCUITests: swipes, persistence, dialogs, game over, abuse pass, 50-swipe soak
xcodebuild ... -only-testing:Cats2048UITests test
```

## Architecture

- `Sources/Core` — shared types (`CoreTypes.swift`), theme + board geometry (`Theme.swift`).
- `Sources/Engine` — `GameEngine` (pure, Codable, injectable RNG, explicit per-move tile
  transitions) and `GestureInterpreter` (pure re-anchoring swipe state machine: multiple
  moves can commit within one continuous drag).
- `Sources/State` — `GameStore` (MainActor source of truth: sequential animation driver,
  one-level undo with charge snapshots, stats, commit-time persistence via UserDefaults).
- `Sources/UI` — main screen, board, banner, HUD, dialogs, stats/settings pages, effects.
- `Sources/Audio` — `AudioManager` over WAVs synthesized by `Scripts/generate_audio.py`
  (Python stdlib only; run it to regenerate `Resources/Audio/*.wav`).
- `Sources/CatOverlay` — isolated SceneKit overlay (primitive-geometry cat, hit-testing
  disabled, self-disabling on any setup failure).
- `Resources/Art` — Codex-generated hand-painted art (paper, loaf banner, 11 cats, icons).

## Game rules

Standard 2048 on 5×5: 90/10 spawns after real moves only, merge-once-per-move resolved from
the swipe side, win at 2048 (counted once, keep playing), game over when no legal move.
Power-ups (cap 9): creating 64 → +1 Undo, 128 → +1 Kill, 256 → +1 Nuke. Undo reverts
board + score + charges (no charge farming) and works on the game-over overlay. If a
power-up empties the board a fresh tile spawns immediately.

## UI-test hooks

Launch arguments (see `LaunchConfig`): `--uitest-reset`, `--uitest-board v0,…,v24`,
`--uitest-seed N`, `--uitest-charges u,k,n`, `--uitest-score N`, `--uitest-best N`,
`--uitest-no-cat`, `--uitest-silent`. Board state is exposed to tests through the hidden
`board_state` accessibility element (25 committed values, row-major).

## Provenance

Spec, contracts, and file-ownership map for the multi-agent build: `CONTRACTS.md`.
