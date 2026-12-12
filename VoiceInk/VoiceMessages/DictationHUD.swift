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

    static let height: CGFloat = 46
    static let bottomInset: CGFloat = 24
    static weak var current: DictationHUD?

    static func leftEdge(for width: CGFloat, on screen: NSScreen) -> CGFloat {
        (screen.frame.midX - width / 2).rounded()
    }

    func present(_ engine: VoiceInkEngine, screen: NSScreen, style: RecorderPanelStyle) {
        let notch = screen.safeAreaInsets.top > 0
        let top = style == .notch || (style == .hybrid && notch)
        var gap: CGFloat = 0
        if top && notch, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            gap = right.minX - left.maxX + 16
        }
        Self.current = self
        let pill = RecordingPill(engine: engine, top: top, gap: gap)
            .fixedSize()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { [weak self] width in
                guard let self, isVisible, width != self.frame.width, let screen = self.screen else { return }
                var resized = self.frame
                resized.size.width = width
                resized.origin.x = Self.leftEdge(for: width, on: screen)
                setFrame(resized, display: true)
            }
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

private struct RecordingPill: View {
    @ObservedObject var engine: VoiceInkEngine
    let top: Bool
    let gap: CGFloat
    @State private var power = Array(repeating: 0.0, count: 21)
    @State private var seconds = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let shadowInset: CGFloat = 16
    @State private var hovering = false
    private var waiting: Bool { engine.recordingState != .recording && engine.recordingState != .starting }

    var body: some View {
        HStack(spacing: top ? 12 : (waiting ? 8 : 12)) {
            let iconSize: CGFloat = top ? 34 : 30
            Image("DictateMark").resizable().interpolation(.high).frame(width: iconSize, height: iconSize)
            if top {
                timer.padding(.leading, gap > 0 ? 8 : 0).padding(.trailing, gap > 0 ? 48 : 0)
                if gap > 0 { Color.clear.frame(width: gap, height: 1) }
            }
            if waiting {
                Text(dictateText("Transcribing…", "Распознаём…"))
                    .font(.system(size: 13, weight: .semibold))
                    .frame(minWidth: top ? 108 : nil)
            } else {
                waveform
                if !top { timer }
            }
            action
        }
        .foregroundStyle(top ? .white : Color(red: 0.08, green: 0.16, blue: 0.23))
        .padding(.leading, top ? 27 : 14)
        .padding(.trailing, top ? 27 : 12)
        .frame(height: top ? 47 : DictationHUD.height)
        .background {
            if top {
                UnevenRoundedRectangle(bottomLeadingRadius: 19, bottomTrailingRadius: 19).fill(.black)
            } else {
                let outline = RoundedRectangle(cornerRadius: DictationHUD.height / 2, style: .circular)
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
            guard engine.recordingState == .recording else { return }
            power = Array(repeating: 0, count: 21)
            while !Task.isCancelled {
                seconds = (engine.recorder.recorder?.sampleCount ?? 0) / 16000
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
            .font(.system(size: top ? 14 : 14.5, weight: .semibold, design: top ? .rounded : .default)).monospacedDigit()
            .frame(minWidth: top ? 48 : 38)
    }

    private var waveform: some View {
        HStack(spacing: top ? 2.5 : 2) {
            ForEach(4..<21, id: \.self) { i in
                let taper = top ? 1.0 : 1 - 0.92 * pow(Double(i - 12) / 8, 2)
                Capsule()
                    .fill(LinearGradient(colors: top ? [.white, .white] :
                        [Color(red: 0.27, green: 0.77, blue: 1), Color(red: 0.04, green: 0.55, blue: 0.92)],
                        startPoint: .top, endPoint: .bottom))
                    .frame(width: top ? 2.6 : 2.2, height: 2.4 + power[i] * taper * 19)
            }
        }
        .frame(width: top ? 108 : 70, height: 24)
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
                if waiting && !top && !hovering {
                    TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { tick in
                        Circle().trim(from: 0, to: 0.77)
                            .stroke(Color(red: 0.03, green: 0.56, blue: 0.92), style: StrokeStyle(lineWidth: 2, lineCap: .round))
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
            .frame(width: top ? 30 : 26, height: top ? 30 : 26).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(waiting ? Text("Cancel") : Text("Stop"))
        .accessibilityLabel(waiting ? Text("Cancel") : Text("Stop"))
    }
}
