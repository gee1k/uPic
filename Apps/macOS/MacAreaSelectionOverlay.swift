import UPicLocalization
import AppKit
import UPicUI

/// Interactive multi-display crosshair overlay for App Sandbox-safe area screenshots.
/// Covers every attached display, lets the user drag a selection rectangle with a
/// live pixel-size HUD, cancels cleanly on Esc / right-click, and returns the
/// selected global AppKit rectangle after dismissing all overlay windows.
@MainActor final class MacAreaSelectionSession {
    private var panels: [AreaOverlayPanel] = []
    private var localKeyMonitor: Any?
    private var globalKeyMonitor: Any?
    private var completion: ((CGRect?) -> Void)?
    private var resignObserver: NSObjectProtocol?
    private var isDragging = false
    private var finished = false

    func begin(completion: @escaping @MainActor (CGRect?) -> Void) {
        guard !finished, panels.isEmpty else { completion(nil); return }
        let screens = NSScreen.screens
        guard !screens.isEmpty else { completion(nil); return }
        self.completion = completion

        let mouseLocation = NSEvent.mouseLocation
        var keyPanel: AreaOverlayPanel?
        for screen in screens {
            let panel = AreaOverlayPanel(screen: screen, session: self)
            panels.append(panel)
            panel.orderFrontRegardless()
            if screen.frame.contains(mouseLocation) {
                keyPanel = panel
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        (keyPanel ?? panels.first)?.makeKeyAndOrderFront(nil)
        NSCursor.crosshair.push()
        mouseMoved(to: mouseLocation)
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: NSApp, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancel() }
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Escape
                self?.finish(with: nil)
                return nil
            }
            return event
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                Task { @MainActor in self?.finish(with: nil) }
            }
        }
    }

    func cancel() {
        finish(with: nil)
    }

    fileprivate func mouseMoved(to location: CGPoint) {
        guard !isDragging else { return }
        let active = panels.first { $0.frame.contains(location) }
        for panel in panels {
            panel.overlayView.showInstruction(panel === active)
        }
    }

    fileprivate func updateDrag(start: CGPoint, current: CGPoint) {
        isDragging = true
        let rect = MacScreenshotGeometry.normalizedRect(from: start, to: current)
        let active = panels.first { $0.frame.contains(current) }
        for panel in panels {
            panel.overlayView.showInstruction(false)
            panel.overlayView.updateSelection(globalRect: rect, showDimensions: panel === active)
        }
    }

    fileprivate func completeDrag(start: CGPoint, end: CGPoint) {
        let rect = MacScreenshotGeometry.normalizedRect(from: start, to: end)
        if rect.width >= MacScreenshotGeometry.minimumSelectionPoints,
           rect.height >= MacScreenshotGeometry.minimumSelectionPoints {
            finish(with: rect)
        } else {
            finish(with: nil)
        }
    }

    private func finish(with rect: CGRect?) {
        guard !finished else { return }
        finished = true
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor); self.localKeyMonitor = nil }
        if let globalKeyMonitor { NSEvent.removeMonitor(globalKeyMonitor); self.globalKeyMonitor = nil }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver); self.resignObserver = nil }
        NSCursor.pop()
        for panel in panels {
            panel.orderOut(nil)
        }
        panels.removeAll()
        let callback = completion
        completion = nil
        callback?(rect)
    }
}

private final class AreaOverlayPanel: NSPanel {
    let overlayView: AreaSelectionOverlayView

    init(screen: NSScreen, session: MacAreaSelectionSession) {
        overlayView = AreaSelectionOverlayView(screen: screen, session: session)
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        setFrame(screen.frame, display: true)
        contentView = overlayView
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        overlayView.cancelSelection()
    }
}

private final class AreaSelectionOverlayView: NSView {
    private let screenFrame: CGRect
    private let backingScale: CGFloat
    private weak var session: MacAreaSelectionSession?
    private var dragStartGlobal: CGPoint?
    private var selectionLocalRect: CGRect?
    private var badgeRect: CGRect?
    private var isShowingInstructionPill = false
    private var trackingAreaRef: NSTrackingArea?

    init(screen: NSScreen, session: MacAreaSelectionSession) {
        self.screenFrame = screen.frame
        self.backingScale = max(screen.backingScaleFactor, 1)
        self.session = session
        super.init(frame: CGRect(origin: .zero, size: screen.frame.size))
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseMoved, .cursorUpdate, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.crosshair.set()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    func cancelSelection() {
        session?.cancel()
    }

    override func mouseMoved(with event: NSEvent) {
        session?.mouseMoved(to: NSEvent.mouseLocation)
    }

    func showInstruction(_ visible: Bool) {
        guard isShowingInstructionPill != visible else { return }
        isShowingInstructionPill = visible
        needsDisplay = true
    }

    func updateSelection(globalRect: CGRect, showDimensions: Bool) {
        let local = CGRect(
            x: globalRect.origin.x - screenFrame.origin.x,
            y: globalRect.origin.y - screenFrame.origin.y,
            width: globalRect.width,
            height: globalRect.height
        )
        let clipped = local.intersection(bounds)
        let nextSelection: CGRect? = clipped.isNull || clipped.isEmpty ? nil : clipped
        // Only the cutout is clipped. The cursor's display measures the entire drag.
        let nextBadge = showDimensions && !local.isEmpty ? local : nil
        guard nextSelection != selectionLocalRect || nextBadge != badgeRect else { return }
        selectionLocalRect = nextSelection
        badgeRect = nextBadge
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let globalPoint = NSEvent.mouseLocation
        dragStartGlobal = globalPoint
        session?.updateDrag(start: globalPoint, current: globalPoint)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStartGlobal else { return }
        session?.updateDrag(start: start, current: NSEvent.mouseLocation)
    }

    override func mouseUp(with event: NSEvent) {
        guard let start = dragStartGlobal else {
            session?.cancel()
            return
        }
        dragStartGlobal = nil
        session?.completeDrag(start: start, end: NSEvent.mouseLocation)
    }

    override func rightMouseDown(with event: NSEvent) {
        session?.cancel()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            session?.cancel()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.clear(bounds)

        // Dimmed backdrop with a crystal-clear even-odd cutout for the dragged selection.
        let scrim = CGMutablePath()
        scrim.addRect(bounds)
        if let rect = selectionLocalRect {
            scrim.addRect(rect)
        }
        context.saveGState()
        context.addPath(scrim)
        context.setFillColor(NSColor.black.withAlphaComponent(selectionLocalRect == nil ? 0.16 : 0.34).cgColor)
        context.fillPath(using: .evenOdd)
        context.restoreGState()

        if let rect = selectionLocalRect {
            // Crisp dark outer hairline + bright white inner hairline for contrast on any wallpaper.
            context.saveGState()
            context.setStrokeColor(NSColor.black.withAlphaComponent(0.45).cgColor)
            context.setLineWidth(1.0)
            context.stroke(rect.insetBy(dx: -0.5, dy: -0.5))
            context.setStrokeColor(NSColor.white.withAlphaComponent(0.95).cgColor)
            context.setLineWidth(1.0)
            context.stroke(rect.insetBy(dx: 0.5, dy: 0.5))
            context.restoreGState()
        }

        if let badgeRect {
            drawDimensionsBadge(for: badgeRect)
        } else if isShowingInstructionPill {
            drawInstructionPill()
        }
    }

    private func drawInstructionPill() {
        let text = L10n.tr("拖动框选截图区域 · 按 Esc 取消")
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let padX: CGFloat = 16
        let padY: CGFloat = 8
        let pill = CGRect(
            x: (bounds.width - size.width - padX * 2) / 2,
            y: bounds.height - 86,
            width: size.width + padX * 2,
            height: size.height + padY * 2
        )
        let path = NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2)
        NSColor(calibratedWhite: 0.08, alpha: 0.78).setFill()
        path.fill()
        NSColor.white.withAlphaComponent(0.18).setStroke()
        path.lineWidth = 1
        path.stroke()
        (text as NSString).draw(
            at: CGPoint(x: pill.minX + padX, y: pill.minY + padY),
            withAttributes: attrs
        )
    }

    private func drawDimensionsBadge(for rect: CGRect) {
        let pixelW = Int((rect.width * backingScale).rounded())
        let pixelH = Int((rect.height * backingScale).rounded())
        let label = "\(pixelW) × \(pixelH)"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let size = (label as NSString).size(withAttributes: attrs)
        let padX: CGFloat = 9
        let padY: CGFloat = 4
        let badgeW = size.width + padX * 2
        let badgeH = size.height + padY * 2

        let preferredY = rect.maxY + 8
        let y: CGFloat = preferredY + badgeH <= bounds.maxY - 8
            ? preferredY
            : max(8, rect.minY - badgeH - 8)
        let x = min(max(8, rect.minX), bounds.maxX - badgeW - 8)
        let badge = CGRect(x: x, y: y, width: badgeW, height: badgeH)

        let path = NSBezierPath(roundedRect: badge, xRadius: 6, yRadius: 6)
        NSColor(calibratedWhite: 0.08, alpha: 0.82).setFill()
        path.fill()
        NSColor.white.withAlphaComponent(0.2).setStroke()
        path.lineWidth = 1
        path.stroke()
        (label as NSString).draw(
            at: CGPoint(x: badge.minX + padX, y: badge.minY + padY),
            withAttributes: attrs
        )
    }
}
