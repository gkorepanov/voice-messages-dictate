import AppKit
import AVFoundation
import SwiftData

@MainActor
final class DictationQueue {
    private final class Job {
        let row: Transcription
        let mode: VoiceMessagesModel
        let accountKey: String
        let previousStatus: String?
        let captureURL: URL?
        var takes: [AsyncStream<Int>] = []
        var frames = 0
        var recognitionError: Error?
        var task: Task<Void, Never>?
        var ocr: Task<String?, Never>?
        var sendKey: FinishAndSendKey = .none
        var issue: String?
        var saved = false
        var progress: DictationProgress?
        var canceled = false
        var stopRequested = false

        init(_ row: Transcription, mode: VoiceMessagesModel, captureURL: URL? = nil) {
            self.captureURL = captureURL
            self.row = row
            self.mode = mode
            accountKey = mode.customModel.apiKey
            previousStatus = row.transcriptionStatus
        }
    }

    private unowned let engine: VoiceInkEngine
    private var context: ModelContext { engine.modelContext }
    private var active: Job?
    private var updates: AsyncStream<Int>.Continuation?
    private var watchdog: Task<Void, Never>?

    init(_ engine: VoiceInkEngine) { self.engine = engine }

    var elapsedSeconds: Int {
        let written = engine.recordingState == .recording ? engine.recorder.recorder?.sampleCount ?? 0 : 0
        return ((active?.frames ?? 0) + written) / DictationStream.rate
    }

    func toggle(send: Bool) async {
        switch engine.recordingState {
        case .idle:
            let row = Transcription(text: "", duration: 0)
            let url = RecordingReserve.folder.appendingPathComponent(row.id.uuidString + ".wav")
            await start(Job(row, mode: VoiceMessagesAccount.shared.model, captureURL: url))
        case .transcribing:
            if let active { await start(active) }
        case .starting: active?.stopRequested = true
        case .recording: await stop(send: send)
        default: break
        }
    }

    private func start(_ job: Job) async {
        guard let url = job.captureURL else { return }
        let row = job.row
        active = job
        // Reserve the next take before the first await. Even a response arriving
        // during microphone startup must wait for this take before pasting.
        let take = AsyncStream<Int>.makeStream(bufferingPolicy: .bufferingNewest(1))
        job.takes.append(take.stream)
        updates = take.continuation
        job.stopRequested = false
        job.sendKey = .none
        engine.activeRecordingStartID = row.id
        engine.recordingState = .starting
        do {
            try RecordingReserve.checkSpace()
            guard await AVCaptureDevice.requestAccess(for: .audio) else { throw Recorder.RecorderError.couldNotStartRecording }
            guard !job.canceled else { throw CancellationError() }
            if job.frames == 0 && job.mode.usesContext {
                job.ocr = ScreenCaptureService.dictateContext()
            }
            try await engine.recorder.startRecording(toOutputFile: url, appendingAfter: job.frames)
            engine.recordedFile = url
            if job.frames == 0 {
                row.audioFileURL = url.absoluteString
                row.transcriptionModelName = job.mode.customModel.displayName
                context.insert(row)
                job.saved = persist()
                recognize(job)
            }
            engine.recordingState = .recording
            if job.canceled || job.stopRequested { await stop(send: false); return }
            SoundManager.shared.playStartSound()
            watch(job)
        } catch {
            if FileManager.default.fileExists(atPath: url.path) {
                if row.modelContext == nil { context.insert(row) }
                repair(row, url)
            }
            job.issue = (error as NSError).code == NSFileWriteOutOfSpaceError
                ? dictateText("Not enough disk space.", "На диске мало места.")
                : dictateText("Couldn’t start recording. Check your microphone and permissions.", "Не удалось начать запись. Проверьте микрофон и доступ к нему.")
            await finish(job)
        }
    }

    private func watch(_ job: Job) {
        watchdog = Task {
            var last = 0
            var changed = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, self.active === job else { return }
                guard let recorder = self.engine.recorder.recorder else {
                    job.issue = dictateText("Microphone disconnected.", "Пропал сигнал микрофона.")
                    await self.stop(send: false)
                    return
                }
                let count = recorder.sampleCount
                if count != last {
                    updates?.yield(count)
                    last = count
                    changed = .now
                } else if changed.duration(to: .now) > .seconds(2) {
                    recorder.fail(.device)
                }
                if recorder.failure != nil { await self.stop(send: false); return }
            }
        }
    }

    private func stop(send: Bool) async {
        guard let job = active, engine.recordingState == .recording, let url = engine.recordedFile else { return }
        engine.recordingState = .busy
        watchdog?.cancel()
        watchdog = nil
        let hardware = engine.recorder.recorder
        await engine.recorder.stopRecording()
        SoundManager.shared.playStopSound()
        job.sendKey = send ? FinishAndSendSettings.selectedKey : .none
        let row = job.row
        let failure = hardware?.failure
        if failure != nil { RecordingReserve.release() }
        repair(row, url, rewriteHeader: failure != nil)
        switch failure {
        case .full: job.issue = dictateText("Disk full.", "На диске закончилось место.")
        case .device: job.issue = dictateText("Microphone disconnected.", "Пропал сигнал микрофона.")
        case .conversion, .overflow: job.issue = dictateText("Audio interrupted.", "Поток звука прервался.")
        case .write: job.issue = dictateText("Couldn’t keep writing audio.", "Не удалось продолжить запись на диск.")
        case nil: break
        }
        let total = Int((row.duration * Double(DictationStream.rate)).rounded())
        if total <= job.frames && job.issue == nil {
            job.issue = dictateText("No readable audio.", "Не удалось прочитать запись.")
        }
        let captured = total - job.frames
        job.frames = total
        job.saved = persist()
        engine.activeRecordingStartID = nil
        engine.recordedFile = nil
        if job.canceled || job.issue != nil || job.recognitionError != nil {
            await finish(job)
            return
        }
        engine.recordingState = .transcribing
        updates?.yield(captured)
        updates?.finish()
        updates = nil
    }

    func cancel() async {
        guard let job = active else { return }
        job.canceled = true
        job.ocr?.cancel()
        job.task?.cancel()
        if engine.recordingState == .recording { await stop(send: false) }
        else if updates == nil { await finish(job) }
    }

    func retry(_ row: Transcription, mode: VoiceMessagesModel, resume: Bool = false) {
        guard engine.recordingState == .idle, row.availableHistoryAudioURL != nil else { return }
        let job = Job(row, mode: mode)
        if resume, row.progress?.model == mode.id { job.progress = row.progress }
        row.transcriptionStatus = TranscriptionStatus.pending.rawValue
        job.saved = persist()
        active = job
        // History playback has no microphone session to extend.
        engine.recordingState = .busy
        (engine.recorderUIManager as? RecorderUIManager)?.isRecorderPanelVisible = true
        recognize(job)
    }

    private func recognize(_ job: Job) {
        job.task = Task {
            do {
                repeat {
                    try Task.checkCancellation()
                    var stream = DictationStream(
                        mode: job.mode, resume: job.progress,
                        manual: job.captureURL == nil && job.progress == nil,
                        accountKey: job.accountKey, ocr: job.ocr
                    ) { progress in
                        try Task.checkCancellation()
                        job.progress = progress
                        job.row.chunkState = try JSONEncoder().encode(progress)
                        if job.previousStatus != TranscriptionStatus.completed.rawValue { job.row.text = progress.text }
                        try self.context.save()
                    }
                    if let url = job.captureURL {
                        let samples = job.takes.removeFirst()
                        try await stream.live(FileHandle(forReadingFrom: url), updates: samples)
                    } else if let url = job.row.availableHistoryAudioURL {
                        try await stream.replay(url)
                    } else { throw CocoaError(.fileNoSuchFile) }
                } while !job.takes.isEmpty
            } catch {
                // A failed request never stops an active microphone.
                guard active === job else { return }
                job.recognitionError = error
                if updates != nil { return }
            }
            await finish(job)
        }
    }

    private func finish(_ job: Job) async {
        guard active === job else { return }
        active = nil
        engine.recordingState = .busy
        engine.activeRecordingStartID = nil
        engine.recordedFile = nil
        if job.issue != nil || job.canceled { job.task?.cancel() }
        job.task = nil
        job.ocr?.cancel()
        updates?.finish()
        updates = nil
        let row = job.row
        if !row.isDeleted, row.modelContext != nil {
            if let url = job.captureURL {
                if row.duration > 0 { archive(row, url) }
                else { RecordingReserve.prepare() }
            }
            await complete(job, error: job.recognitionError, paste: job.captureURL != nil)
        } else if let issue = job.issue, !job.canceled {
            NotificationManager.shared.showNotification(title: issue, type: .error)
        }
        engine.recordingState = .idle
        await engine.recorderUIManager?.dismissRecorderPanel()
    }

    private func complete(_ job: Job, error: Error?, paste: Bool) async {
        let row = job.row
        let result = job.progress?.text ?? ""
        if job.canceled || job.issue != nil || error != nil || result.isEmpty {
            if job.previousStatus == TranscriptionStatus.completed.rawValue {
                row.transcriptionStatus = job.previousStatus
            } else if job.canceled {
                row.transcriptionStatus = TranscriptionStatus.canceled.rawValue
            } else {
                row.transcriptionStatus = (job.issue == nil && error == nil ? TranscriptionStatus.silence : .failed).rawValue
            }
            job.saved = persist()
            guard !job.canceled else { return }
            if let issue = job.issue {
                notify(job, issue)
            } else if let error {
                let reason: String
                if let api = error as? VoiceMessagesAPIError { reason = api.localizedDescription }
                else if let network = error as? URLError, [.cannotConnectToHost, .cannotFindHost, .notConnectedToInternet, .dnsLookupFailed].contains(network.code) {
                    reason = dictateText("You’re offline. Try again when you reconnect.", "Нет связи. Попробуйте ещё раз, когда появится интернет.")
                } else {
                    reason = dictateText("Couldn’t get the text. Minutes may have been used.", "Не удалось получить текст. Минуты могли списаться.")
                }
                notify(job, reason)
            } else {
                DictationHUD.current?.showNoVoice()
            }
            return
        }
        row.text = result
        row.rawText = nil
        row.enhancedText = nil
        row.transcriptionModelName = job.mode.customModel.displayName
        row.transcriptionStatus = TranscriptionStatus.completed.rawValue
        _ = try? SessionMetricRecorder.recordRecorderSession(transcription: row, model: job.mode.customModel,
                                                            in: context, timestamp: row.timestamp)
        job.saved = persist()
        DashboardStatsCache.statsDidChange()
        if job.saved {
            NotificationCenter.default.post(name: .transcriptionCompleted, object: row, userInfo: ["dictation": paste])
        } else {
            notify(job, dictateText("History unavailable.", "История недоступна."))
        }
        if paste {
            let outcome = await CursorPaster.startPasteAtCursor(result, sendKey: job.sendKey).value
            if job.sendKey.isEnabled && outcome.result.didPostPasteCommand && !job.canceled {
                try? await Task.sleep(for: .milliseconds(150))
                if !job.canceled { CursorPaster.performSendKey(job.sendKey) }
            }
        } else {
            let id = row.id
            NotificationManager.shared.showNotification(
                title: dictateText("Text updated in History", "Текст обновлён в истории"), type: .success,
                actionButton: (dictateText("Open", "К записи"), { HistoryNavigator.open(id) }))
        }
    }

    private func notify(_ job: Job, _ reason: String) {
        let row = job.row
        let id = row.id
        let url = row.availableHistoryAudioURL
        let seconds = Int(row.duration)
        let time = seconds == 0 ? dictateText("under a second", "меньше секунды")
                                : String(format: "%d:%02d", seconds / 60, seconds % 60)
        let saved = url != nil && row.duration > 0
        let detail = saved
            ? (job.saved ? dictateText("Saved \(time) in History.", "Сохранили \(time) в истории.")
                         : dictateText("Audio saved to disk.", "Файл сохранён на диске."))
            : dictateText("Couldn’t verify saved audio.", "Не удалось подтвердить сохранение звука.")
        let history = job.saved && saved
        NotificationManager.shared.showNotification(title: reason + " " + detail, type: .error, duration: 9,
            actionButton: (history ? dictateText("History", "К записи") : "Finder", {
                if history { HistoryNavigator.open(id) }
                else { NSWorkspace.shared.activateFileViewerSelecting([url ?? RecordingReserve.folder]) }
            }))
    }

    private func persist() -> Bool {
        do {
            try context.save()
            return !context.container.configurations.contains { $0.isStoredInMemoryOnly }
        } catch { return false }
    }

    private func repair(_ row: Transcription, _ url: URL, rewriteHeader: Bool = true) {
        do {
            if rewriteHeader { try CaptureWAV.repair(url) }
            let file = try AVAudioFile(forReading: url)
            row.duration = Double(file.length) / file.processingFormat.sampleRate
            row.audioFileURL = url.absoluteString
        } catch { row.duration = 0 }
    }

    private func archive(_ row: Transcription, _ source: URL) {
        let dest = AppDirectories.recordings.appendingPathComponent(row.id.uuidString + ".m4a")
        Task {
            defer { RecordingReserve.prepare() }
            do {
                try await Task.detached(priority: .utility) {
                    try VoiceMessagesUploadAudio.archive(source, to: dest)
                }.value
                guard !row.isDeleted, row.modelContext != nil else { return }
                row.audioFileURL = dest.absoluteString
                if persist() {
                    try FileManager.default.removeItem(at: source)
                } else {
                    row.audioFileURL = source.absoluteString
                    let job = Job(row, mode: VoiceMessagesAccount.shared.model)
                    notify(job, dictateText("History unavailable.", "История недоступна."))
                }
            } catch {
                guard !row.isDeleted, row.modelContext != nil else { return }
                if row.availableHistoryAudioURL == source {
                    let job = Job(row, mode: VoiceMessagesAccount.shared.model)
                    job.saved = persist()
                    notify(job, dictateText("Couldn’t compress the recording.", "Не удалось сжать запись."))
                }
            }
        }
    }

    func recover() {
        let folder = RecordingReserve.folder
        RecordingReserve.prepare()
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        let pending = TranscriptionStatus.pending.rawValue
        let interrupted = (try? context.fetch(FetchDescriptor<Transcription>(predicate: #Predicate { $0.transcriptionStatus == pending }))) ?? []
        for row in interrupted { row.transcriptionStatus = TranscriptionStatus.failed.rawValue }
        for file in files where file.pathExtension == "wav" {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { continue }
            do {
                let existing = try context.fetch(FetchDescriptor<Transcription>(predicate: #Predicate { $0.id == id })).first
                let row = existing ?? Transcription(text: "", duration: 0, transcriptionStatus: .failed)
                repair(row, file)
                guard row.duration > 0 else { continue }
                if existing == nil {
                    row.id = id
                    row.timestamp = (try? file.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
                    context.insert(row)
                }
                archive(row, file)
            } catch { continue }
        }
        _ = persist()
    }
}
