// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppKit
import DishCore
import DishEngine
import QuartzCore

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
            options: [.activeInKeyWindow, .mouseMoved, .inVisibleRect],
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
        guard let window, let metalLayer = layer as? CAMetalLayer else {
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

    private func refreshScreenMetrics() {
        guard let win = window else { return }
        publishLayerMetrics(screen: win.screen)
        let metrics = currentDisplayMetrics(for: win)
        renderer.updateFrameRate(maxFramesPerSecond: metrics.refreshHz)
        renderer.updateDisplayEdr(supported: Self.screenSupportsEdr(win.screen))
        callbacks.onDisplayMetricsChanged(metrics)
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

    override func mouseMoved(with event: NSEvent) {
        if routesDirectInput {
            forwardPointerMotion(event)
            if sessionMode == .desktop, !pointerLocked {
                let loc = convert(event.locationInWindow, from: nil)
                if bounds.height > 40, bounds.height - loc.y <= 4,
                   loc.x > bounds.width * 0.3, loc.x < bounds.width * 0.7
                {
                    callbacks.onTopEdgeSummon()
                }
            }
        } else {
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

    private func forwardPointerMotion(_ event: NSEvent) {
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

    private static func mapOtherMouseButton(_ buttonNumber: Int) -> UInt8 {
        switch buttonNumber {
        case 2: 2
        case 3: 4
        case 4: 5
        default: 2
        }
    }

    private static func screenSupportsEdr(_ screen: NSScreen?) -> Bool {
        let current = screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1.0
        let potential = screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1.0
        return current > 1.0 || potential > 1.0
    }

    /// Initial layer size setup performed on `@MainActor` strictly BEFORE
    /// `renderer.attach` spawns `ScreenRenderThread`.
    private func applyInitialLayerMetrics(metalLayer: CAMetalLayer, screen: NSScreen?) {
        let scale = screen?.backingScaleFactor ?? window?.backingScaleFactor ?? 2.0
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(width: max(1, bounds.width * scale), height: max(1, bounds.height * scale))
    }

    /// Lock-free atomic drawable metric publication so `ScreenRenderThread`
    /// exclusively mutates `CAMetalLayer.drawableSize` and `contentsScale`.
    private func publishLayerMetrics(screen: NSScreen?) {
        let scale = Double(screen?.backingScaleFactor ?? window?.backingScaleFactor ?? 2.0)
        let widthPx = Int(max(1.0, (Double(bounds.width) * scale).rounded()))
        let heightPx = Int(max(1.0, (Double(bounds.height) * scale).rounded()))
        mailbox.updateDrawableMetrics(widthPx: widthPx, heightPx: heightPx, backingScale: scale)
    }

    private func removeScreenObserver() {
        for observer in screenObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        screenObservers.removeAll()
    }
}
