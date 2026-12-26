#if os(macOS)
import AppKit
import SwiftUI

/// Native macOS pointer/scroll/trackpad input overlay for `CityRealityView`.
/// Kept behind `#if os(macOS)` so `CodeMapScene` remains portable to visionOS.
struct MacSceneInputOverlay: NSViewRepresentable {
    var onHover: (CGPoint?) -> Void
    var onClick: (CGPoint) -> Void
    var onDoubleClick: (CGPoint) -> Void
    var onOrbit: (Float, Float) -> Void
    var onPan: (Float, Float) -> Void
    var onZoom: (Float) -> Void

    func makeNSView(context: Context) -> SceneInputNSView {
        let view = SceneInputNSView()
        updateCallbacks(on: view)
        return view
    }

    func updateNSView(_ nsView: SceneInputNSView, context: Context) {
        updateCallbacks(on: nsView)
    }

    private func updateCallbacks(on view: SceneInputNSView) {
        view.onHover = onHover
        view.onClick = onClick
        view.onDoubleClick = onDoubleClick
        view.onOrbit = onOrbit
        view.onPan = onPan
        view.onZoom = onZoom
    }
}

final class SceneInputNSView: NSView {
    var onHover: ((CGPoint?) -> Void)?
    var onClick: ((CGPoint) -> Void)?
    var onDoubleClick: ((CGPoint) -> Void)?
    var onOrbit: ((Float, Float) -> Void)?
    var onPan: ((Float, Float) -> Void)?
    var onZoom: ((Float) -> Void)?

    private var trackingArea: NSTrackingArea?
    private var leftDownPoint: CGPoint?
    private var lastDragPoint: CGPoint?
    private var didDragLeft = false
    private var isPanningLeft = false

    private var lastRightDragPoint: CGPoint?
    private var lastOtherDragPoint: CGPoint?

    // Flip coordinates so (0, 0) is top-left, matching SwiftUI & CameraRig.ray(at:viewportSize:).
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    private func localPoint(from event: NSEvent) -> CGPoint {
        convert(event.locationInWindow, from: nil)
    }

    // MARK: - Hover

    override func mouseMoved(with event: NSEvent) {
        guard leftDownPoint == nil, lastRightDragPoint == nil, lastOtherDragPoint == nil else { return }
        onHover?(localPoint(from: event))
    }

    override func mouseExited(with event: NSEvent) {
        onHover?(nil)
    }

    // MARK: - Left Mouse (Orbit, Shift/Option Pan, Click, Double-Click)

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let pt = localPoint(from: event)
        leftDownPoint = pt
        lastDragPoint = pt
        didDragLeft = false
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        isPanningLeft = mods.contains(.shift) || mods.contains(.option)
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = localPoint(from: event)
        guard let down = leftDownPoint, let prev = lastDragPoint else { return }

        let totalDist = hypot(pt.x - down.x, pt.y - down.y)
        if totalDist >= 3.5 {
            didDragLeft = true
        }
        guard didDragLeft else { return }

        onHover?(nil)
        let dx = Float(pt.x - prev.x)
        let dy = Float(pt.y - prev.y)
        lastDragPoint = pt

        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let panNow = isPanningLeft || mods.contains(.shift) || mods.contains(.option)
        if panNow {
            onPan?(dx, dy)
        } else {
            onOrbit?(dx, dy)
        }
    }

    override func mouseUp(with event: NSEvent) {
        let pt = localPoint(from: event)
        let wasDrag = didDragLeft
        leftDownPoint = nil
        lastDragPoint = nil
        didDragLeft = false
        isPanningLeft = false

        guard !wasDrag else {
            onHover?(pt)
            return
        }

        if event.clickCount >= 2 {
            onDoubleClick?(pt)
        } else {
            onClick?(pt)
        }
    }

    // MARK: - Right & Middle Mouse (Pan)

    override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        lastRightDragPoint = localPoint(from: event)
        onHover?(nil)
    }

    override func rightMouseDragged(with event: NSEvent) {
        let pt = localPoint(from: event)
        guard let prev = lastRightDragPoint else {
            lastRightDragPoint = pt
            return
        }
        let dx = Float(pt.x - prev.x)
        let dy = Float(pt.y - prev.y)
        lastRightDragPoint = pt
        onPan?(dx, dy)
    }

    override func rightMouseUp(with event: NSEvent) {
        lastRightDragPoint = nil
        onHover?(localPoint(from: event))
    }

    override func otherMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        lastOtherDragPoint = localPoint(from: event)
        onHover?(nil)
    }

    override func otherMouseDragged(with event: NSEvent) {
        let pt = localPoint(from: event)
        guard let prev = lastOtherDragPoint else {
            lastOtherDragPoint = pt
            return
        }
        let dx = Float(pt.x - prev.x)
        let dy = Float(pt.y - prev.y)
        lastOtherDragPoint = pt
        onPan?(dx, dy)
    }

    override func otherMouseUp(with event: NSEvent) {
        lastOtherDragPoint = nil
        onHover?(localPoint(from: event))
    }

    // MARK: - Scroll Wheel & Trackpad Pinch Zoom

    override func scrollWheel(with event: NSEvent) {
        let deltaY = Float(event.scrollingDeltaY)
        guard abs(deltaY) > 0.001 else { return }

        // Trackpad two-finger scroll reports fine pixel deltas; mouse wheel reports line notches.
        let sensitivity: Float = event.hasPreciseScrollingDeltas ? 0.0065 : 0.075
        let clamped = max(-0.45, min(0.45, deltaY * sensitivity))
        let factor = exp(clamped)
        onZoom?(factor)
        onHover?(localPoint(from: event))
    }

    override func magnify(with event: NSEvent) {
        let factor = max(0.5, min(2.0, Float(1.0 + event.magnification)))
        onZoom?(factor)
    }
}
#endif
