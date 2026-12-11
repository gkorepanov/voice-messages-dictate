import SwiftUI

struct AppNotificationView: View {
    let title: String
    let type: NotificationType
    let countdown: NotificationCountdown
    let onClose: () -> Void
    let onTap: (() -> Void)?
    var actionButton: (label: String, action: () -> Void)? = nil
    var onHover: ((Bool) -> Void)? = nil

    enum NotificationType {
        case error
        case warning
        case info
        case success
        case copied

        var iconName: String {
            switch self {
            case .error: return "xmark.octagon.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .info: return "info.circle.fill"
            case .success: return "checkmark.circle.fill"
            case .copied: return "doc.on.clipboard.fill"
            }
        }

        var iconColor: Color {
            switch self {
            case .error: return AppTheme.Status.error
            case .warning: return AppTheme.Text.onAccent
            case .info: return AppTheme.Text.onAccent
            case .success: return AppTheme.Text.onAccent
            case .copied: return AppTheme.Text.onAccent
            }
        }
    }

    var body: some View {
        let font = NSFont.systemFont(ofSize: 13, weight: .medium)
        let textWidth = min(300, ceil((title as NSString).size(withAttributes: [.font: font]).width) + 2)
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 34, height: 34)
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color(red: 0.08, green: 0.16, blue: 0.24))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: textWidth, alignment: .leading)
            if let actionButton {
                Button(actionButton.label) {
                    actionButton.action()
                    onClose()
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(red: 0.06, green: 0.54, blue: 0.88))
                .buttonBorderShape(.capsule)
                .fixedSize()
            }
        }
        .fixedSize()
        .padding(.leading, 9).padding(.trailing, 16).padding(.vertical, 9)
        .background(LinearGradient(colors: [.white, Color(red: 0.94, green: 0.98, blue: 1)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.white, lineWidth: 1))
        .contentShape(Rectangle())
        .background(HoverTracker { hovering in onHover?(hovering) })
        // A click anywhere runs the notification's action, if any, and dismisses it.
        .onTapGesture {
            onTap?()
            onClose()
        }
        .accessibilityAction(.escape) { onClose() }
    }
}

struct NotificationCountdown {
    let duration: TimeInterval
    var deadline: Date
    /// Set while paused, for example while the pointer is over the notification.
    var pausedRemaining: TimeInterval? = nil

    var isPaused: Bool { pausedRemaining != nil }

    func fraction(at date: Date) -> Double {
        guard duration > 0 else { return 0 }
        let remaining = pausedRemaining ?? max(0, deadline.timeIntervalSince(date))
        return min(1, remaining / duration)
    }
}

// Tracks the pointer even when VoiceInk is not the active app; never takes clicks.
private struct HoverTracker: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: TrackingView, context: Context) {
        view.onChange = onChange
    }

    final class TrackingView: NSView {
        var onChange: ((Bool) -> Void)?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self
            ))
        }

        override func mouseEntered(with event: NSEvent) { onChange?(true) }
        override func mouseExited(with event: NSEvent) { onChange?(false) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
