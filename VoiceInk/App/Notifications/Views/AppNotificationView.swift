import SwiftUI

struct AppNotificationView: View {
    let title: String
    let type: NotificationType
    let onClose: () -> Void
    let onTap: (() -> Void)?
    var actionButton: (label: String, action: () -> Void)? = nil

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
            Image("DictateMark").resizable().interpolation(.high).frame(width: 34, height: 34)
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
                .buttonStyle(DictationButton())
                .fixedSize()
            }
            if type == .error {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DictationPalette.secondary)
                        .frame(width: 24, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Close"))
            }
        }
        .environment(\.colorScheme, .light)
        .fixedSize()
        .padding(.leading, 9).padding(.trailing, 16).padding(.vertical, 9)
        .background(LinearGradient(colors: [.white, Color(red: 0.94, green: 0.98, blue: 1)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.white, lineWidth: 1))
        .contentShape(Rectangle())
        // A click anywhere runs the notification's action, if any, and dismisses it.
        .onTapGesture {
            onTap?()
            onClose()
        }
        .accessibilityAction(.escape) { onClose() }
    }
}
