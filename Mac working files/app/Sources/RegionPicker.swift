import AppKit
import CoreGraphics

/// Full-screen drag-to-select region picker for the display under the pointer.
///
/// Returns a CGRect in **Quartz screen coordinates** (origin top-left) ready for
/// `CGWindowListCreateImage`. Returns nil if the user cancels (ESC) or makes a
/// tiny selection (< 10×10).
@MainActor
enum RegionPicker {
    static func pick(onComplete: @escaping (CGRect?) -> Void) {
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) })
                ?? NSScreen.main else {
            onComplete(nil)
            return
        }
        let win = RegionPickerWindow(screen: screen, onComplete: onComplete)
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

final class RegionPickerWindow: NSWindow {
    private let onComplete: (CGRect?) -> Void
    private var finished = false

    init(screen: NSScreen, onComplete: @escaping (CGRect?) -> Void) {
        self.onComplete = onComplete
        super.init(
            contentRect: screen.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        self.backgroundColor = .clear
        self.isOpaque = false
        self.hasShadow = false
        self.level = .screenSaver
        self.ignoresMouseEvents = false
        self.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        self.acceptsMouseMovedEvents = true
        self.isReleasedWhenClosed = false

        let view = RegionPickerView(screen: screen) { [weak self] rect in
            self?.finish(with: rect)
        }
        self.contentView = view
        self.initialFirstResponder = view
        // Set window frame to match the chosen screen exactly.
        self.setFrame(screen.frame, display: true)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    private func finish(with rect: CGRect?) {
        guard !finished else { return }
        finished = true
        self.orderOut(nil)
        onComplete(rect)
    }
}

final class RegionPickerView: NSView {
    private let screen: NSScreen
    private let onComplete: (CGRect?) -> Void
    private var startPoint: CGPoint?
    private var currentRect: CGRect?
    private var trackingArea: NSTrackingArea?

    init(screen: NSScreen, onComplete: @escaping (CGRect?) -> Void) {
        self.screen = screen
        self.onComplete = onComplete
        super.init(frame: CGRect(origin: .zero, size: screen.frame.size))
        self.wantsLayer = true
        NSCursor.crosshair.push()
    }
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    deinit { NSCursor.pop() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area = trackingArea { removeTrackingArea(area) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseMoved, .cursorUpdate, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }

    override func mouseDown(with event: NSEvent) {
        startPoint = event.locationInWindow
        currentRect = .zero
        needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start = startPoint else { return }
        let p = event.locationInWindow
        currentRect = CGRect(
            x: min(start.x, p.x), y: min(start.y, p.y),
            width: abs(p.x - start.x), height: abs(p.y - start.y)
        )
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        let nsRect = currentRect ?? .zero
        startPoint = nil
        currentRect = nil
        needsDisplay = true
        if nsRect.width < 10 || nsRect.height < 10 {
            onComplete(nil)
            return
        }
        // Convert the local AppKit selection to global Quartz coordinates.
        // AppKit's origin is at the lower-left of the main display; Quartz's
        // origin is at its upper-left. This also handles displays to either side.
        let globalX = screen.frame.minX + nsRect.minX
        let globalMaxY = screen.frame.minY + nsRect.maxY
        let mainDisplayHeight = CGDisplayBounds(CGMainDisplayID()).height
        let quartz = CGRect(
            x: globalX,
            y: mainDisplayHeight - globalMaxY,
            width: nsRect.width,
            height: nsRect.height
        )
        onComplete(quartz)
    }
    override func keyDown(with event: NSEvent) {
        // ESC cancels
        if event.keyCode == 53 {
            onComplete(nil)
        } else {
            super.keyDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        // Dim overlay everywhere except inside the selection rectangle.
        NSColor.black.withAlphaComponent(0.32).setFill()
        bounds.fill()
        if let rect = currentRect, rect.width > 0 && rect.height > 0 {
            // Punch a hole
            NSColor.clear.setFill()
            rect.fill(using: .copy)
            // Border
            NSColor.controlAccentColor.setStroke()
            let path = NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5))
            path.lineWidth = 1.5
            path.stroke()
            // Dimensions label
            let label = "\(Int(rect.width)) × \(Int(rect.height))"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                .foregroundColor: NSColor.white,
            ]
            let size = (label as NSString).size(withAttributes: attrs)
            let pad: CGFloat = 6
            let chip = NSRect(
                x: rect.maxX - size.width - pad * 2 - 4,
                y: rect.minY - size.height - pad * 2 - 6,
                width: size.width + pad * 2,
                height: size.height + pad
            )
            NSColor.black.withAlphaComponent(0.7).setFill()
            NSBezierPath(roundedRect: chip, xRadius: 4, yRadius: 4).fill()
            (label as NSString).draw(at: NSPoint(x: chip.minX + pad, y: chip.minY + pad / 2 - 1), withAttributes: attrs)
        }
        // Hint at top-center
        if currentRect == nil {
            let hint = "Drag to select a region   ·   ESC to cancel"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium),
                .foregroundColor: NSColor.white.withAlphaComponent(0.95),
            ]
            let size = (hint as NSString).size(withAttributes: attrs)
            let pad: CGFloat = 10
            let chip = NSRect(
                x: (bounds.width - size.width) / 2 - pad,
                y: bounds.height - size.height - pad - 60,
                width: size.width + pad * 2,
                height: size.height + pad
            )
            NSColor.black.withAlphaComponent(0.7).setFill()
            NSBezierPath(roundedRect: chip, xRadius: 6, yRadius: 6).fill()
            (hint as NSString).draw(at: NSPoint(x: chip.minX + pad, y: chip.minY + pad / 2 - 1), withAttributes: attrs)
        }
    }
}
