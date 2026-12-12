import AppKit
import SwiftUI

@MainActor
final class NotificationManager {
    static let shared = NotificationManager()

    // Room below the pill for the slide in and out.
    static let slideDistance: CGFloat = 10

    private let presentation = NotificationPresentation()
    private var panel: NSPanel?
    private var dismissal: Task<Void, Never>?
    private var pending: (item: NotificationPresentation.Item, duration: TimeInterval)?
    private var isHiding = false
    // Bumped by every show and hide, so a stale hide never closes a newer notification.
    private var generation = 0

    private init() {}

    @discardableResult
    func showNotification(
        title: String,
        type: AppNotificationView.NotificationType,
        duration: TimeInterval = 3.0,
        onTap: (() -> Void)? = nil,
        actionButton: (label: String, action: () -> Void)? = nil
    ) -> UUID {
        let item = NotificationPresentation.Item(
            id: UUID(),
            title: title,
            type: type,
            onTap: onTap,
            actionButton: actionButton
        )
        if VoiceMessages.simplifiedUI, DictationHUD.current?.isVisible == true {
            // The mic owns this spot. Don't cover a newer recording or play the
            // error sound into it if an older request finishes in the background.
            if type == .error || pending?.item.type != .error { pending = (item, duration) }
        } else if let screen = RecorderScreenResolver.resolve() {
            let top = VoiceMessages.simplifiedUI && DictationHUD.usesTop(.stored, on: screen)
            show(item, duration: duration, on: screen, atTop: top)
        }
        return item.id
    }

    func recorderPresented() {
        SoundManager.shared.stopErrorSound()
        guard let panel, panel.isVisible else { return }
        dismissal?.cancel()
        generation += 1
        panel.orderOut(nil)
        presentation.isShown = false
        presentation.item = nil
        isHiding = false
    }

    func recorderDismissed(on display: NSScreen?, atTop: Bool) {
        guard let pending else { return }
        self.pending = nil
        guard let screen = display ?? RecorderScreenResolver.resolve() else { return }
        show(pending.item, duration: pending.duration, on: screen, atTop: atTop)
    }

    private func show(_ notification: NotificationPresentation.Item, duration: TimeInterval, on screen: NSScreen, atTop: Bool) {
        if VoiceMessages.simplifiedUI, notification.type != .error, presentation.item?.type == .error,
           presentation.isShown, !isHiding { return }

        var item = notification
        if atTop { item.topInset = screen.safeAreaInsets.top }
        if item.type == .error { SoundManager.shared.playErrorSound() }
        generation += 1
        isHiding = false
        let size = Self.pillSize(for: item)
        let frame = Self.panelFrame(for: size, on: screen, atTop: atTop)

        if let panel, panel.isVisible, presentation.item != nil, presentation.isShown {
            // Replace in place: the text cross-fades and the pill resizes.
            withAnimation(.easeInOut(duration: 0.2)) {
                presentation.item = item
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            let panel = self.panel ?? makePanel()
            self.panel = panel
            presentation.isShown = false
            presentation.item = item
            panel.setFrame(frame, display: true)
            panel.orderFrontRegardless()
            // Let the hidden state render once so the appearance animates.
            DispatchQueue.main.async { [presentation, id = item.id] in
                guard presentation.item?.id == id else { return }
                withAnimation(Self.appearAnimation) {
                    presentation.isShown = true
                }
            }
        }

        scheduleDismiss(after: duration, id: item.id)
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: item.title,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ]
        )
    }

    func dismissNotification() {
        pending = nil
        guard let panel, presentation.item != nil, !isHiding else { return }
        dismissal?.cancel()
        dismissal = nil
        isHiding = true
        generation += 1
        let hideGeneration = generation

        withAnimation(.easeIn(duration: 0.2)) {
            presentation.isShown = false
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { [weak self] in
            guard let self, self.generation == hideGeneration else { return }
            panel.orderOut(nil)
            self.presentation.item = nil
            self.isHiding = false
        }
    }

    func dismissNotification(ifCurrent notificationID: UUID) {
        if pending?.item.id == notificationID { pending = nil }
        guard presentation.item?.id == notificationID, !isHiding else { return }
        dismissNotification()
    }

    // MARK: - Private

    private static var appearAnimation: Animation {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? .easeOut(duration: 0.2)
            : .spring(response: 0.35, dampingFraction: 0.8)
    }

    private func makePanel() -> NSPanel {
        let hostingView = NSHostingView(
            rootView: NotificationHostView(
                presentation: presentation,
                onClose: { [weak self] id in self?.dismissNotification(ifCurrent: id) }
            )
        )
        hostingView.sizingOptions = []

        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.contentView = hostingView
        panel.isFloatingPanel = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 3)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.isMovableByWindowBackground = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        return panel
    }

    private func scheduleDismiss(after delay: TimeInterval, id: UUID) {
        dismissal?.cancel()
        dismissal = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) }
            catch { return }
            self?.dismissNotification(ifCurrent: id)
        }
    }

    private static func pillSize(for item: NotificationPresentation.Item) -> NSSize {
        NSHostingView(
            rootView: AppNotificationView(
                title: item.title,
                type: item.type,
                onClose: {},
                onTap: nil,
                actionButton: item.actionButton,
                topInset: item.topInset
            )
        ).fittingSize
    }

    private static func panelFrame(for size: NSSize, on screen: NSScreen, atTop: Bool) -> NSRect {
        // Keep the visible lower edge exactly where the recording pill was.
        let y = atTop ? screen.frame.maxY - size.height
                      : screen.visibleFrame.minY + DictationHUD.bottomInset - slideDistance
        return NSRect(x: DictationHUD.leftEdge(for: size.width, on: screen), y: y,
                      width: size.width, height: size.height + (atTop ? 0 : slideDistance))
    }
}

@MainActor
final class NotificationPresentation: ObservableObject {
    struct Item {
        let id: UUID
        let title: String
        let type: AppNotificationView.NotificationType
        let onTap: (() -> Void)?
        let actionButton: (label: String, action: () -> Void)?
        var topInset: CGFloat?
    }

    @Published var item: Item?
    @Published var isShown = false
}

private struct NotificationHostView: View {
    @ObservedObject var presentation: NotificationPresentation
    let onClose: (UUID) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let top = presentation.item?.topInset != nil
        let moved = !presentation.isShown && !reduceMotion
        ZStack(alignment: .top) {
            if let item = presentation.item {
                AppNotificationView(
                    title: item.title,
                    type: item.type,
                    onClose: { onClose(item.id) },
                    onTap: item.onTap,
                    actionButton: item.actionButton,
                    topInset: item.topInset
                )
                .id(item.id)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .offset(y: moved ? (top ? -1 : 1) * NotificationManager.slideDistance : 0)
        .scaleEffect(moved && !top ? 0.96 : 1, anchor: .bottom)
        .opacity(presentation.isShown ? 1 : 0)
    }
}
