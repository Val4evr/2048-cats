import CoreGraphics
import Foundation

// MARK: - GestureInterpreter

/// Pure, UI-free swipe interpreter driving the 2048 board.
///
/// It is a small re-anchoring state machine: a stroke starts with ``began(at:allowedRect:)``,
/// every drag update is fed through ``changed(to:)`` and the stroke finishes with ``ended()``.
/// A single update yields **at most one** ``MoveDirection``; when it commits, the anchor moves to
/// the current point so one long stroke can commit several times (drag right across three cells and
/// you get three `.right` moves) without ever emitting a burst from one update.
///
/// Geometry uses screen coordinates: `+x` is right, `+y` is **down**. The dominant axis of
/// `p - anchor` decides the orientation (`|dx| >= |dy|` → horizontal, ties resolve to horizontal)
/// and the sign of that axis' component decides the direction. The magnitude must be *strictly*
/// greater than ``threshold`` — a displacement of exactly `threshold` never commits.
///
/// Strokes that begin outside `allowedRect` (e.g. the finger went down on a button rather than the
/// board) are inert for their entire lifetime: they never emit, no matter how far they travel or how
/// deep into the board they wander.
///
/// The type is a value type and holds no UI references, so it can live in a `@State` / view struct
/// and is trivially testable.
struct GestureInterpreter {

    /// Default commit distance in points.
    static let defaultThreshold: CGFloat = 28

    /// Distance the dominant axis must strictly exceed before a direction is committed.
    /// Non-positive values are clamped to zero when evaluating a stroke.
    var threshold: CGFloat

    // MARK: Internal state

    private enum Phase {
        /// No stroke in flight.
        case idle
        /// Stroke in flight; `anchor` is the point the next displacement is measured from.
        case tracking(anchor: CGPoint)
        /// Stroke in flight but permanently disabled (began outside the allowed rect).
        case inert
    }

    private var phase: Phase = .idle

    // MARK: Lifecycle

    init(threshold: CGFloat = GestureInterpreter.defaultThreshold) {
        self.threshold = threshold
    }

    /// True while a live stroke can still commit directions.
    var isTracking: Bool {
        if case .tracking = phase { return true }
        return false
    }

    /// The point the next displacement is measured from, or `nil` when no live stroke is tracking.
    var anchor: CGPoint? {
        if case .tracking(let anchor) = phase { return anchor }
        return nil
    }

    // MARK: Stroke input

    /// Starts a stroke at `p`, replacing any stroke already in flight.
    ///
    /// - Parameters:
    ///   - p: The touch-down location, in the same coordinate space every later ``changed(to:)``
    ///     point uses.
    ///   - allowedRect: When non-`nil`, only touch-downs inside this rectangle start a live stroke;
    ///     anything else produces an inert stroke that never emits. Follows `CGRect.contains`
    ///     semantics, so the min edges are inside and the max edges are outside. Pass `nil` to
    ///     accept touch-downs anywhere.
    mutating func began(at p: CGPoint, allowedRect: CGRect? = nil) {
        guard p.x.isFinite, p.y.isFinite else {
            phase = .inert
            return
        }
        if let rect = allowedRect, !rect.standardized.contains(p) {
            phase = .inert
            return
        }
        phase = .tracking(anchor: p)
    }

    /// Feeds one drag update.
    ///
    /// - Returns: The committed direction, or `nil` when this update did not cross the threshold
    ///   (or the stroke is inert / not in flight). At most one direction per call; on a commit the
    ///   anchor is moved to `p`, so any overshoot beyond the threshold is deliberately discarded
    ///   rather than queued up as extra moves.
    mutating func changed(to p: CGPoint) -> MoveDirection? {
        guard case .tracking(let anchor) = phase else { return nil }
        guard p.x.isFinite, p.y.isFinite else { return nil }

        let dx = p.x - anchor.x
        let dy = p.y - anchor.y
        let isHorizontal = abs(dx) >= abs(dy)
        let dominant = isHorizontal ? dx : dy

        guard abs(dominant) > max(threshold, 0) else { return nil }

        // Re-anchor so a continuing stroke measures the next displacement from here.
        phase = .tracking(anchor: p)

        if isHorizontal {
            return dominant > 0 ? .right : .left
        } else {
            // Screen coordinates: +y points down.
            return dominant > 0 ? .down : .up
        }
    }

    /// Ends the current stroke. Later ``changed(to:)`` calls emit nothing until the next
    /// ``began(at:allowedRect:)``, and any inert marking is cleared for the next stroke.
    mutating func ended() {
        phase = .idle
    }
}
