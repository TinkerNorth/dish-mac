// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppKit
import DishCore
import DishEngine
import QuartzCore

/// Pure top-edge summon geometry with canonical 150 ms dwell and MacBook Pro notch exclusion (M-11).
struct PlayTopEdgeHotspot: Equatable, Sendable {
    static let dwellSeconds: TimeInterval = 0.150
    static let triggerBandHeight: CGFloat = 6.0

    static func contains(point: CGPoint, bounds: CGRect, notchRect: CGRect?) -> Bool {
        guard bounds.height > 40, bounds.width > 120, bounds.height - point.y <= triggerBandHeight else { return false }
        if let notch = notchRect, point.x >= notch.minX - 8, point.x <= notch.maxX + 8 {
            return false
        }
        return point.x >= bounds.width * 0.15 && point.x <= bounds.width * 0.85
    }
}

/// AppKit `NSView` hosting a `CAMetalLayer` driven by off-main `PictureMetalRenderer`,
/// plus D-99 Game Mode vs. Desktop Mode pointer, scroll, and FPS pointer-lock forwarding.
@MainActor
final class PictureMetalHostView: NSView {

    struct InputCallbacks {
        var onPointerAbs: @MainActor (UInt16, UInt16) -> Void = { _, _ in }
        var onPointerRel: @MainActor (Int16, Int16) -> Void = { _, _ in }
        var onMouseButton: @MainActor (UInt8, Bool) -> Void = { _, _ in }
        var onScroll: @MainActor (Int16, Int16) -> Void = { _, _ in }
        var onTopEdgeSummon: @MainActor () -> Void = {}
        var onCursorInsideChanged: @MainActor (Bool) -> Void = { _ in }
        var onDisplayMetricsChanged: @MainActor (ScreenDisplayMetrics) -> Void = { _ in }
    }

    private let mailbox: ScreenFrameMailbox
    private let renderer: PictureMetalRenderer
    private let onSingleClick: () -> Void
    private let onDoubleClick: () -> Void
    private var callbacks: InputCallbacks
    private var sessionMode: ScreenSessionMode = .game
    private var pointerLocked = false
    private var overlayVisible = false
    private var screenObservers: [NSObjectProtocol] = []
    private var pendingSingleClick: DispatchWorkItem?
    private var topEdgeDwellWorkItem: DispatchWorkItem?
    private var trackingAreaRef: NSTrackingArea?

    init(
        mailbox: ScreenFrameMailbox,
        onSingleClick: @escaping () -> Void = {},
        onDoubleClick: @escaping () -> Void,
        callbacks: InputCallbacks = InputCallbacks()
    ) {
        self.mailbox = mailbox
        renderer = PictureMetalRenderer(mailbox: mailbox)
        self.onSingleClick = onSingleClick
        self.onDoubleClick = onDoubleClick
        self.callbacks = callbacks
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        nil
    }

    func updateMode(
        sessionMode: ScreenSessionMode,
        pointerLocked: Bool,
        overlayVisible: Bool,
        callbacks: InputCallbacks
    ) {
        self.sessionMode = sessionMode
        self.pointerLocked = pointerLocked
        self.overlayVisible = overlayVisible
        self.callbacks = callbacks
        if overlayVisible || sessionMode != .desktop || pointerLocked {
            cancelTopEdgeDwell()
        }
    }

    override var acceptsFirstResponder: Bool {
        true
    }

    override func makeBackingLayer() -> CALayer {
        CAMetalLayer()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeScreenObserver()
        pendingSingleClick?.cancel()
        pendingSingleClick = nil
        cancelTopEdgeDwell()
        guard let window, let metalLayer = layer as? CAMetalLayer else {
            callbacks.onCursorInsideChanged(false)
            renderer.detach()
            return
        }
        window.acceptsMouseMovedEvents = true
        applyInitialLayerMetrics(metalLayer: metalLayer, screen: window.screen)
        publishLayerMetrics(screen: window.screen)
        let metrics = currentDisplayMetrics(for: window)
        callbacks.onDisplayMetricsChanged(metrics)
        renderer.attach(
            to: metalLayer,
            maxFramesPerSecond: metrics.refreshHz,
            displaySupportsEdr: Self.screenSupportsEdr(window.screen)
        )
        let handleScreenChange: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshScreenMetrics()
            }
        }
        let center = NotificationCenter.default
        screenObservers = [
            center.addObserver(forName: NSWindow.didChangeScreenNotification, object: window, queue: .main, using: handleScreenChange),
            center.addObserver(
                forName: NSWindow.didChangeScreenProfileNotification,
                object: window,
                queue: .main,
                using: handleScreenChange
            ),
            center.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main,
                using: handleScreenChange
            )
        ]
    }

    override func layout() {
        super.layout()
        if layer is CAMetalLayer {
            publishLayerMetrics(screen: window?.screen)
            renderer.markNeedsRedraw()
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if layer is CAMetalLayer {
            publishLayerMetrics(screen: window?.screen)
            renderer.markNeedsRedraw()
        }
    }

    private var routesDirectInput: Bool {
        !overlayVisible && (sessionMode == .desktop || pointerLocked)
    }

    override func mouseEntered(with _: NSEvent) {
        callbacks.onCursorInsideChanged(true)
    }

    override func mouseExited(with _: NSEvent) {
        cancelTopEdgeDwell()
        callbacks.onCursorInsideChanged(false)
    }

    override func mouseMoved(with event: NSEvent) {
        if routesDirectInput {
            forwardPointerMotion(event)
            if sessionMode == .desktop, !pointerLocked {
                let loc = convert(event.locationInWindow, from: nil)
                if PlayTopEdgeHotspot.contains(point: loc, bounds: bounds, notchRect: notchRectInViewCoordinates()) {
                    scheduleTopEdgeDwellIfNeeded()
                } else {
                    cancelTopEdgeDwell()
                }
            } else {
                cancelTopEdgeDwell()
            }
        } else {
            cancelTopEdgeDwell()
            super.mouseMoved(with: event)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if routesDirectInput {
            forwardPointerMotion(event)
        } else {
            super.mouseDragged(with: event)
        }
    }

    override func rightMouseDragged(with event: NSEvent) {
        if routesDirectInput {
            forwardPointerMotion(event)
        } else {
            super.rightMouseDragged(with: event)
        }
    }

    override func otherMouseDragged(with event: NSEvent) {
        if routesDirectInput {
            forwardPointerMotion(event)
        } else {
            super.otherMouseDragged(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        if routesDirectInput {
            forwardPointerMotion(event)
            callbacks.onMouseButton(1, true)
            return
        }
        if event.clickCount == 2 {
            pendingSingleClick?.cancel()
            pendingSingleClick = nil
            onDoubleClick()
        } else if event.clickCount == 1 {
            pendingSingleClick?.cancel()
            let item = DispatchWorkItem { [weak self] in
                self?.pendingSingleClick = nil
                self?.onSingleClick()
            }
            pendingSingleClick = item
            let delay = min(max(NSEvent.doubleClickInterval, 0.15), 0.25)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        } else {
            super.mouseDown(with: event)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if routesDirectInput {
            callbacks.onMouseButton(1, false)
        } else {
            super.mouseUp(with: event)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if routesDirectInput {
            forwardPointerMotion(event)
            callbacks.onMouseButton(3, true)
        } else {
            super.rightMouseDown(with: event)
        }
    }

    override func rightMouseUp(with event: NSEvent) {
        if routesDirectInput {
            callbacks.onMouseButton(3, false)
        } else {
            super.rightMouseUp(with: event)
        }
    }

    override func otherMouseDown(with event: NSEvent) {
        if routesDirectInput {
            forwardPointerMotion(event)
            callbacks.onMouseButton(Self.mapOtherMouseButton(event.buttonNumber), true)
        } else {
            super.otherMouseDown(with: event)
        }
    }

    override func otherMouseUp(with event: NSEvent) {
        if routesDirectInput {
            callbacks.onMouseButton(Self.mapOtherMouseButton(event.buttonNumber), false)
        } else {
            super.otherMouseUp(with: event)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard routesDirectInput else {
            super.scrollWheel(with: event)
            return
        }
        let scale: Double = event.hasPreciseScrollingDeltas ? 4.0 : 120.0
        let vertical = Int16(clamping: Int((Double(event.scrollingDeltaY) * scale).rounded()))
        let horizontal = Int16(clamping: Int((Double(event.scrollingDeltaX) * scale).rounded()))
        if vertical != 0 || horizontal != 0 {
            callbacks.onScroll(vertical, horizontal)
        }
    }
}

private extension PictureMetalHostView {
    func refreshScreenMetrics() {
        guard let win = window else { return }
        publishLayerMetrics(screen: win.screen)
        let metrics = currentDisplayMetrics(for: win)
        renderer.updateFrameRate(maxFramesPerSecond: metrics.refreshHz)
        renderer.updateDisplayEdr(supported: Self.screenSupportsEdr(win.screen))
        callbacks.onDisplayMetricsChanged(metrics)
    }

    func scheduleTopEdgeDwellIfNeeded() {
        guard topEdgeDwellWorkItem == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            topEdgeDwellWorkItem = nil
            if sessionMode == .desktop, !pointerLocked, !overlayVisible {
                callbacks.onTopEdgeSummon()
            }
        }
        topEdgeDwellWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + PlayTopEdgeHotspot.dwellSeconds, execute: item)
    }

    func cancelTopEdgeDwell() {
        topEdgeDwellWorkItem?.cancel()
        topEdgeDwellWorkItem = nil
    }

    func notchRectInViewCoordinates() -> CGRect? {
        guard let window,
              let screen = window.screen,
              let left = screen.auxiliaryTopLeftArea,
              let right = screen.auxiliaryTopRightArea,
              !left.isEmpty,
              !right.isEmpty else
        {
            return nil
        }
        let notchScreenRect = CGRect(
            x: left.maxX,
            y: min(left.minY, right.minY),
            width: max(0, right.minX - left.maxX),
            height: max(left.height, right.height)
        )
        guard notchScreenRect.width > 0 else { return nil }
        let winRect = window.convertFromScreen(notchScreenRect)
        return convert(winRect, from: nil)
    }

    func forwardPointerMotion(_ event: NSEvent) {
        if pointerLocked {
            let dx = Int16(clamping: Int(event.deltaX.rounded()))
            let dy = Int16(clamping: Int(event.deltaY.rounded()))
            if dx != 0 || dy != 0 {
                callbacks.onPointerRel(dx, dy)
            }
            return
        }
        let loc = convert(event.locationInWindow, from: nil)
        let size = mailbox.latestVideoSize
        let vidW = size.width > 0 ? size.width : Int(max(1, bounds.width))
        let vidH = size.height > 0 ? size.height : Int(max(1, bounds.height))
        if let mapped = PlayPointerGeometry.mapToVideoNormalized(
            pointX: Double(loc.x),
            pointY: Double(bounds.height - loc.y),
            viewWidth: Double(bounds.width),
            viewHeight: Double(bounds.height),
            videoWidth: vidW,
            videoHeight: vidH
        ) {
            callbacks.onPointerAbs(mapped.x, mapped.y)
        }
    }

    static func mapOtherMouseButton(_ buttonNumber: Int) -> UInt8 {
        switch buttonNumber {
        case 2: 2
        case 3: 4
        case 4: 5
        default: 2
        }
    }

    static func screenSupportsEdr(_ screen: NSScreen?) -> Bool {
        let current = screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1.0
        let potential = screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1.0
        return current > 1.0 || potential > 1.0
    }

    /// Initial layer size setup performed on `@MainActor` strictly BEFORE
    /// `renderer.attach` spawns `ScreenRenderThread`.
    func applyInitialLayerMetrics(metalLayer: CAMetalLayer, screen: NSScreen?) {
        let scale = screen?.backingScaleFactor ?? window?.backingScaleFactor ?? 2.0
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(width: max(1, bounds.width * scale), height: max(1, bounds.height * scale))
    }

    /// Updates `CAMetalLayer.contentsScale` and `drawableSize` strictly on `@MainActor`
    /// (`ERR-WIRE-16`) and publishes atomic metrics for `ScreenRenderThread` redraw detection.
    func publishLayerMetrics(screen: NSScreen?) {
        let scale = screen?.backingScaleFactor ?? window?.backingScaleFactor ?? 2.0
        let widthPx = max(1.0, (bounds.width * scale).rounded())
        let heightPx = max(1.0, (bounds.height * scale).rounded())
        if let metalLayer = layer as? CAMetalLayer {
            let targetSize = CGSize(width: widthPx, height: heightPx)
            if abs(metalLayer.contentsScale - scale) > 0.001 || metalLayer.drawableSize != targetSize {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                metalLayer.contentsScale = scale
                metalLayer.drawableSize = targetSize
                CATransaction.commit()
            }
        }
        mailbox.updateDrawableMetrics(widthPx: Int(widthPx), heightPx: Int(heightPx), backingScale: Double(scale))
    }

    func removeScreenObserver() {
        for observer in screenObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        screenObservers.removeAll()
    }
}
