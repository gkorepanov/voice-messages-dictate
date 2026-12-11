import SwiftUI

@MainActor
final class DictationHUD: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    func present(_ engine: VoiceInkEngine, screen: NSScreen, style: RecorderPanelStyle) {
        let notch = screen.safeAreaInsets.top > 0
        let top = style == .notch || (style == .hybrid && notch)
        var gap: CGFloat = 0
        if top && notch, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            gap = right.minX - left.maxX + 16
        }
        let view = NSHostingView(rootView: RecordingPill(engine: engine, top: top, gap: gap))
        let size = view.fittingSize
        contentView = view
        let y = top ? screen.frame.maxY - size.height : screen.visibleFrame.minY + 24
        let frame = NSRect(x: (screen.frame.midX - size.width / 2).rounded(), y: y, width: size.width, height: size.height)
        let animate = !isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        setFrame(animate ? frame.offsetBy(dx: 0, dy: top ? 10 : -8) : frame, display: true)
        alphaValue = animate ? 0 : 1
        orderFrontRegardless()
        if animate {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.21
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().setFrame(frame, display: true)
                animator().alphaValue = 1
            }
        }
    }
}

private struct RecordingPill: View {
    @ObservedObject var engine: VoiceInkEngine
    let top: Bool
    let gap: CGFloat
    @State private var power = Array(repeating: 0.0, count: 21)
    @State private var seconds = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var waiting: Bool { engine.recordingState != .recording }
    private var ink: Color { top ? .white : Color(red: 0.08, green: 0.16, blue: 0.23) }

    var body: some View {
        HStack(spacing: top ? 12 : 14) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 34, height: 34)
            Text(String(format: "%02d:%02d", seconds / 60, seconds % 60))
                .font(.system(size: 14, weight: .semibold, design: .rounded)).monospacedDigit()
                .frame(minWidth: 48)
                .padding(.leading, gap > 0 ? 8 : 0)
                .padding(.trailing, gap > 0 ? 48 : 0)
            if gap > 0 { Color.clear.frame(width: gap, height: 1) }
            Group {
                if waiting {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(engine.recordingState == .transcribing
                            ? dictateText("Transcribing", "Распознаём") : dictateText("One moment", "Секунду"))
                            .font(.system(size: 12, weight: .medium))
                    }
                } else {
                    HStack(spacing: 2.5) {
                        ForEach(0..<(top ? 17 : 21), id: \.self) { i in
                            Capsule()
                                .fill(LinearGradient(colors: top ? [.white, .white] :
                                    [Color(red: 0.27, green: 0.77, blue: 1), Color(red: 0.04, green: 0.55, blue: 0.92)],
                                    startPoint: .top, endPoint: .bottom))
                                .frame(width: 2.6, height: 3 + power[i] * (top ? 19 : 23))
                        }
                    }
                    .offset(y: top ? 1 : 0)
                    .animation(reduceMotion ? nil : .linear(duration: 0.065), value: power)
                }
            }.frame(width: 108, height: 28)
            Button {
                Task {
                    if waiting { await engine.cancelRecording() }
                    else { await engine.toggleRecord() }
                }
            } label: {
                ZStack {
                    Circle().fill(top ? .white.opacity(0.15) : Color.pink.opacity(0.09))
                    if waiting { Image(systemName: "xmark").font(.system(size: 11, weight: .bold)) }
                    else { RoundedRectangle(cornerRadius: 2.7).frame(width: 10, height: 10) }
                }
                .foregroundStyle(top ? .white : Color(red: 0.95, green: 0.29, blue: 0.34))
                .frame(width: 30, height: 30).contentShape(Circle())
            }.buttonStyle(.plain)
            .accessibilityLabel(waiting ? Text("Cancel") : Text("Stop"))
        }
        .foregroundStyle(ink)
        .padding(.leading, top ? 27 : 10).padding(.trailing, top ? 27 : 13)
        .frame(height: top ? 47 : 52)
        .background {
            if top {
                UnevenRoundedRectangle(bottomLeadingRadius: 19, bottomTrailingRadius: 19).fill(.black)
            } else {
                Capsule().fill(.ultraThinMaterial)
                    .overlay(Capsule().fill(LinearGradient(colors: [.white.opacity(0.96),
                        Color(red: 0.95, green: 0.98, blue: 1).opacity(0.88)], startPoint: .topLeading, endPoint: .bottomTrailing)))
                    .overlay(Capsule().strokeBorder(.white.opacity(0.94), lineWidth: 1))
            }
        }
        .environment(\.colorScheme, top ? .dark : .light)
        .task(id: engine.recordingState) {
            guard !waiting else { return }
            power = Array(repeating: 0, count: 21)
            while !Task.isCancelled {
                seconds = (engine.recorder.recorder?.sampleCount ?? 0) / 16000
                power.removeFirst()
                power.append(min(1, max(0, engine.recorder.audioMeterSnapshot().averagePower)))
                try? await Task.sleep(for: .milliseconds(reduceMotion ? 180 : 65))
            }
        }
    }
}
