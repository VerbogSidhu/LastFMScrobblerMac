import AppKit
import Combine
import SwiftUI

/// Borderless, see-through, always-on-top panel that never takes focus.
final class OverlayPanel: NSPanel {
    init(size: NSSize) {
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        // Every Space, over full-screen apps, and left out of Mission Control and Cmd-Tab.
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
        animationBehavior = .none
        title = "Lyrics"
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    // When click-through is off, any click on the panel drags it.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, !ignoresMouseEvents {
            performDrag(with: event)
            return
        }
        super.sendEvent(event)
    }
}

@MainActor
final class PanelController {
    /// Room for the widest card plus its shadow margin; everything outside the card is
    /// see-through and lets clicks reach the windows below. Tall enough for a four-line
    /// lyric, the next line, and the footnote.
    static let size = NSSize(
        width: OverlayMetrics.maxTextWidth + 2 * OverlayMetrics.horizontalPadding + 2 * OverlayMetrics.margin + 8,
        height: 300
    )
    /// Same spot as the original card: about 10pt under the menu bar and 14pt from the right edge.
    private static let defaultInset = CGPoint(x: 6, y: 2)

    private let panel: OverlayPanel
    private let settings: OverlaySettings
    private var cancellables = Set<AnyCancellable>()
    private var isPlacing = false

    init(lyrics: LyricsController, settings: OverlaySettings) {
        self.settings = settings
        panel = OverlayPanel(size: Self.size)

        let root = OverlayView()
            .environmentObject(lyrics)
            .environmentObject(settings)
        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = []
        hosting.frame = NSRect(origin: .zero, size: Self.size)
        panel.contentView = hosting

        applyClickThrough(settings.clickThrough)
        place()

        settings.$clickThrough
            .dropFirst()
            .sink { [weak self] value in
                MainActor.assumeIsolated { self?.applyClickThrough(value) }
            }
            .store(in: &cancellables)

        settings.$isVisible
            .dropFirst()
            .sink { [weak self] visible in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if visible { self.panel.orderFrontRegardless() } else { self.panel.orderOut(nil) }
                }
            }
            .store(in: &cancellables)

        settings.$resetPositionToken
            .dropFirst()
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.settings.savedInset = nil
                    self?.place()
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.place() }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSWindow.didMoveNotification, object: panel)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.rememberPosition() }
            }
            .store(in: &cancellables)
    }

    /// The screen with the menu bar.
    private var screen: NSScreen? { NSScreen.screens.first ?? NSScreen.main }

    private func place() {
        guard let frame = screen?.visibleFrame else { return }
        let inset = settings.savedInset ?? Self.defaultInset
        var origin = NSPoint(
            x: frame.maxX - Self.size.width - inset.x,
            y: frame.maxY - Self.size.height - inset.y
        )
        origin.x = min(max(origin.x, frame.minX), frame.maxX - Self.size.width)
        origin.y = min(max(origin.y, frame.minY), frame.maxY - Self.size.height)
        isPlacing = true
        panel.setFrameOrigin(origin)
        isPlacing = false
        if settings.isVisible { panel.orderFrontRegardless() }
        LyricsLog.write("Panel placed at \(NSStringFromRect(panel.frame)) on screen \(NSStringFromRect(frame)), visible: \(panel.isVisible), level: \(panel.level.rawValue)")
    }

    private func rememberPosition() {
        guard !isPlacing, !settings.clickThrough, let frame = screen?.visibleFrame else { return }
        settings.savedInset = CGPoint(x: frame.maxX - panel.frame.maxX, y: frame.maxY - panel.frame.maxY)
    }

    private func applyClickThrough(_ on: Bool) {
        panel.ignoresMouseEvents = on
    }
}
