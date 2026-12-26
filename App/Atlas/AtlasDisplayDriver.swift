import AppKit
import QuartzCore
import StudyAtlas

/// Local to one AppKit surface. A display link exists only while this window
/// has outstanding input or a discrete command in flight. Never poll at idle.
@MainActor final class AtlasDisplayDriver: NSObject {
    private enum Dimension { case space, time }
    private struct Command {
        let dimension: Dimension
        let motion: AtlasMotion
        let pivot: CGPoint?
        let destination: CGPoint?
        let card: String?
        var progress: CGFloat = 0
    }
    private struct Scrub {
        var goal: Double
        let point: CGPoint
        let card: String?
    }

    private struct Disclosure {
        let plan: CanopyFold
        let start: TimeInterval
        let from: AtlasCamera
        let to: AtlasCamera
    }
    private var disclosure: Disclosure?
    private(set) var frame: CanopyFold.Frame?
    private(set) var camera: AtlasCamera?

    func fold(_ view: AtlasSurface, transition: CanopyFold, from: AtlasCamera, to: AtlasCamera) {
        reset()
        guard view.window?.isVisible == true && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            return
        }
        disclosure = Disclosure(plan: transition, start: CACurrentMediaTime(), from: from, to: to)
        frame = transition.frame(at: 0)
        camera = from
        attach(view)
    }

    private weak var surface: AtlasSurface?
    private var link: CADisplayLink?
    private var command: Command?
    private var pending: Scrub?
    private var activeScrub = false

    private func attach(_ surface: AtlasSurface) {
        self.surface = surface
        if link == nil {
            let next = surface.displayLink(target: self, selector: #selector(refresh(_:)))
            link = next
            next.add(to: .main, forMode: .common)
        }
    }

    private func reset() {
        link?.invalidate()
        link = nil
        command = nil
        if disclosure != nil {
            disclosure = nil
            frame = nil
            camera = nil
            surface?.invalidateMap()
        }
        activeScrub = false
        pending = nil
    }

    /// Finish a direct gesture exactly; a discrete animation can instead be
    /// interrupted at the frame under the pointer.
    func interrupt(commitInput: Bool = true) {
        let next = pending
        reset()
        if commitInput, let next {
            surface?.model?.stretch(to: next.goal, at: next.point, following: next.card)
        }
    }

    /// AppKit suspends display callbacks when this view is occluded.
    /// Leave no hidden link retaining the old projection or pending input.
    func finish() {
        if let model = surface?.model, model.mode != nil, command != nil {
            present(model, at: .infinity)
        }
        interrupt()
    }

    /// Retain the actual sum of all log-scale deltas. Only the most recent
    /// target needs a new O(n) temporal layout for a given display refresh.
    func scrub(_ view: AtlasSurface, by delta: Double, at point: CGPoint, card: String?) {
        guard let model = view.model else { return }
        scrub(view, to: (pending?.goal ?? model.time.expansion) + delta, at: point, card: card)
    }

    func scrub(_ view: AtlasSurface, to target: Double, at point: CGPoint, card: String?) {
        guard let model = view.model, target.isFinite else { return }
        let goal = min(600, max(0, target))
        if command != nil || disclosure != nil { interrupt() }
        if !activeScrub || view.window == nil {
            // No extra frame of latency at gesture start.
            model.stretch(to: goal, at: point, following: card)
            if view.window != nil {
                activeScrub = true
                attach(view)
            }
        } else {
            pending = Scrub(goal: goal, point: point, card: card)
        }
    }

    func zoom(
        _ view: AtlasSurface, by delta: Double, at point: CGPoint, destination: CGPoint? = nil,
        absolute: Bool = false
    ) {
        guard let model = view.model, delta.isFinite else { return }
        if activeScrub || disclosure != nil { interrupt() }
        let start = model.camera.exponent
        let base =
            !absolute && command?.dimension == .space && destination == nil && command?.destination == nil
            ? (command?.motion.target ?? start) : start
        let target = min(400, max(-400, base + delta))
        move(view, dimension: .space, from: start, to: target, pivot: point, destination: destination, card: nil)
    }

    func stretch(_ view: AtlasSurface, by delta: Double, at point: CGPoint? = nil, card: String? = nil) {
        guard let model = view.model, delta.isFinite else { return }
        if activeScrub || disclosure != nil { interrupt() }
        let start = model.time.expansion
        let base = command?.dimension == .time ? (command?.motion.target ?? start) : start
        move(
            view, dimension: .time, from: start, to: min(600, max(0, base + delta)), pivot: point, destination: nil,
            card: card)
    }

    private func move(
        _ view: AtlasSurface, dimension: Dimension, from start: Double, to target: Double,
        pivot: CGPoint?, destination: CGPoint?, card: String?
    ) {
        let now = CACurrentMediaTime()
        let velocity = command?.dimension == dimension ? command?.motion.sample(at: now).velocity ?? 0 : 0
        let animated = view.window?.isVisible == true && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let duration = animated ? min(0.28, 0.14 + abs(target - start) * 0.054) : 0
        let motion = AtlasMotion(from: start, to: target, at: now, duration: duration, velocity: velocity)
        command = Command(dimension: dimension, motion: motion, pivot: pivot, destination: destination, card: card)
        if animated && start != target {
            attach(view)
        } else if let model = view.model {
            present(model, at: now + duration)
            reset()
        }
    }

    @objc private func refresh(_ sender: CADisplayLink) {
        guard let view = surface, let model = view.model, view.window != nil,
            model.mode != nil
        else { reset(); return }
        if let change = disclosure {
            let progress = (sender.targetTimestamp - change.start) / 0.24
            guard progress < 1, model.mode == .tree, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            else {
                reset()
                return
            }
            let current = change.plan.frame(at: progress)
            frame = current
            camera = change.from.interpolating(to: change.to, progress: current.cameraProgress)
            view.invalidateMap()
        } else if !view.enabled {
            reset()
        } else if let scrub = pending {
            pending = nil
            model.stretch(to: scrub.goal, at: scrub.point, following: scrub.card)
        } else if command != nil {
            let next =
                NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? Double.infinity : sender.targetTimestamp
            present(model, at: next)
            if command == nil { reset() }
        } else {
            reset()
        }
    }

    private func present(_ model: AtlasSession, at instant: TimeInterval) {
        guard var next = command else { return }
        let sample = next.motion.sample(at: instant)
        switch next.dimension {
        case .time:
            model.stretch(to: sample.value, at: next.pivot, following: next.card)
        case .space:
            let start = next.pivot ?? model.center
            let dx = (next.destination?.x ?? start.x) - start.x
            let dy = (next.destination?.y ?? start.y) - start.y
            let current = CGPoint(x: start.x + dx * next.progress, y: start.y + dy * next.progress)
            model.zoom(stops: sample.value - model.camera.exponent, at: current)
            if next.destination != nil {
                let t = sample.progress - next.progress
                model.pan(CGSize(width: dx * t, height: dy * t))
            }
        }
        next.progress = sample.progress
        command = sample.finished ? nil : next
    }
}
