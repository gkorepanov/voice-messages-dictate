import SwiftUI

@MainActor
final class DictationHUD: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    static let height: CGFloat = 52
    static let bottomInset: CGFloat = 24
    static weak var current: DictationHUD?
    private(set) var atTop = false

    static func usesTop(_ style: RecorderPanelStyle, on screen: NSScreen) -> Bool {
        style == .notch || (style == .hybrid && screen.safeAreaInsets.top > 0)
    }

    static func leftEdge(for width: CGFloat, on screen: NSScreen) -> CGFloat {
        (screen.frame.midX - width / 2).rounded()
    }

    private let feedback = PillFeedback()
    private var dismissal: Task<Void, Never>?

    func showNoVoice() {
        guard isVisible else { return }
        feedback.silent = true
        ignoresMouseEvents = true
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: PillFeedback.message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        dismissal?.cancel()
        dismissal = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.dismissal = nil
            self?.dismiss()
        }
    }

    func dismiss() {
        // Release the recording hotkey immediately, even while the message is visible.
        guard dismissal == nil else { return }
        let display = screen
        orderOut(nil)
        contentView = nil
        NotificationManager.shared.recorderDismissed(on: display, atTop: atTop)
    }

    func present(_ engine: VoiceInkEngine, screen: NSScreen, style: RecorderPanelStyle) {
        let notch = screen.safeAreaInsets.top > 0
        let top = Self.usesTop(style, on: screen)
        atTop = top
        NotificationManager.shared.recorderPresented()
        var gap: CGFloat = 0
        if top && notch, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            gap = right.minX - left.maxX + 16
        }
        Self.current = self
        dismissal?.cancel()
        dismissal = nil
        ignoresMouseEvents = false
        feedback.silent = false
        let pill = RecordingPill(engine: engine, feedback: feedback, top: top, gap: gap).fixedSize()
        let view = NSHostingView(rootView: pill)
        let size = view.fittingSize
        view.sizingOptions = []
        contentView = view
        let y = top ? screen.frame.maxY - size.height : screen.visibleFrame.minY + Self.bottomInset - RecordingPill.shadowInset
        let frame = NSRect(x: Self.leftEdge(for: size.width, on: screen), y: y, width: size.width, height: size.height)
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

private final class PillFeedback: ObservableObject {
    @Published var silent = false
    static var message: String { dictateText("No voice detected", "Речь не обнаружена") }
}

private struct RecordingPill: View {
    @ObservedObject var engine: VoiceInkEngine
    @ObservedObject var feedback: PillFeedback
    let top: Bool
    let gap: CGFloat
    @State private var power = Array(repeating: 0.0, count: 21)
    @State private var seconds = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let shadowInset: CGFloat = 16
    @State private var hovering = false
    private var waiting: Bool { [.busy, .transcribing, .enhancing].contains(engine.recordingState) }

    var body: some View {
        HStack(spacing: top ? 10 : 8) {
            // Equal wings keep the physical cutout centered for every state.
            HStack(spacing: 10) {
                Image("DictateMark").resizable().interpolation(.high).frame(width: 34, height: 34)
                if top { timer }
            }
            .frame(width: gap > 0 ? 130 : nil)
            if gap > 0 { Color.clear.frame(width: gap, height: 1) }
            Group {
                if feedback.silent {
                    Text(PillFeedback.message)
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: top ? 130 : 128, alignment: top ? .center : .leading)
                } else {
                    HStack(spacing: 8) {
                        Group {
                            if waiting {
                                Text(dictateText("Transcribing…", "Распознаём…"))
                                    .font(.system(size: 13, weight: .semibold))
                            } else if top {
                                waveform
                            } else {
                                HStack(spacing: 9) {
                                    waveform
                                    timer
                                }
                            }
                        }
                        .frame(width: 94)
                        action
                    }
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.82)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.13), value: waiting)
        }
        .foregroundStyle(top ? .white : Color(red: 0.08, green: 0.16, blue: 0.23))
        .padding(.leading, top ? 18 : 10)
        .padding(.trailing, top ? 18 : 10)
        .frame(height: top ? 44 : DictationHUD.height)
        .background {
            if top {
                UnevenRoundedRectangle(bottomLeadingRadius: 19, bottomTrailingRadius: 19).fill(.black)
            } else {
                let outline = RoundedRectangle(cornerRadius: 22, style: .continuous)
                outline.fill(LinearGradient(colors: [.white, Color(red: 0.93, green: 0.975, blue: 1)],
                                            startPoint: .topLeading, endPoint: .bottomTrailing))
                    .padding(1)
                    .background(.white, in: outline)
                    .compositingGroup()
                    .shadow(color: Color(red: 0.10, green: 0.44, blue: 0.74).opacity(0.13), radius: 7, y: 3)
                    .shadow(color: Color(red: 0.10, green: 0.38, blue: 0.60).opacity(0.07), radius: 1, y: 1)
            }
        }
        .padding(top ? 0 : Self.shadowInset)
        .environment(\.colorScheme, top ? .dark : .light)
        .task(id: engine.recordingState) {
            if engine.recordingState == .starting { seconds = engine.dictations.elapsedSeconds }
            guard engine.recordingState == .recording else { return }
            power = Array(repeating: 0, count: 21)
            while !Task.isCancelled {
                seconds = engine.dictations.elapsedSeconds
                // The meter's moving average erases syllables when plotted as a history.
                let db = Double(engine.recorder.recorder?.averagePower ?? -160)
                power.removeFirst()
                power.append(min(1, max(0, (db + 58) / 32)))
                try? await Task.sleep(for: .milliseconds(reduceMotion ? 180 : 45))
            }
        }
    }

    private var timer: some View {
        Text(String(format: "%02d:%02d", seconds / 60, seconds % 60))
            .font(.system(size: 14, weight: .semibold, design: top ? .rounded : .default)).monospacedDigit()
            .frame(minWidth: top ? 48 : 38)
    }

    private var waveform: some View {
        HStack(spacing: top ? 2.5 : 2) {
            ForEach((top ? 6 : 10)..<21, id: \.self) { i in
                let taper = top ? 1 - 0.85 * pow(Double(i - 13) / 7, 2) : 1 - 0.92 * pow(Double(i - 15) / 5, 2)
                Capsule()
                    .fill(LinearGradient(colors: top ? [.white, .white] :
                        [Color(red: 0.27, green: 0.77, blue: 1), Color(red: 0.04, green: 0.55, blue: 0.92)],
                        startPoint: .top, endPoint: .bottom))
                    .frame(width: top ? 2.6 : 2.35, height: 2.4 + power[i] * taper * 19)
            }
        }
        .frame(width: top ? 94 : 46, height: 24)
        .offset(y: top ? 1 : 0)
        .animation(reduceMotion ? nil : .linear(duration: 0.045), value: power)
    }

    private var action: some View {
        Button {
            Task {
                if waiting { await engine.cancelRecording() }
                else if engine.recordingState == .recording { await engine.toggleRecord() }
            }
        } label: {
            ZStack {
                if waiting && !hovering {
                    TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { tick in
                        Circle().trim(from: 0, to: 0.77)
                            .stroke(top ? .white : Color(red: 0.03, green: 0.56, blue: 0.92), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(reduceMotion ? -90 : tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360))
                            .frame(width: 14, height: 14)
                    }
                } else {
                    Circle().fill(top ? .white.opacity(0.15) : Color.pink.opacity(0.08))
                    if waiting { Image(systemName: "xmark").font(.system(size: 11, weight: .bold)) }
                    else { RoundedRectangle(cornerRadius: 2.5).frame(width: 9, height: 9) }
                }
            }
            .foregroundStyle(top ? .white : Color(red: 0.95, green: 0.29, blue: 0.34))
            .frame(width: top ? 28 : 26, height: top ? 28 : 26).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(waiting ? Text("Cancel") : Text("Stop"))
        .accessibilityLabel(waiting ? Text("Cancel") : Text("Stop"))
    }
}
