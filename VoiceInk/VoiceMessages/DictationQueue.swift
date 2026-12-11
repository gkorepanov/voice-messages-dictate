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
        let updates = AsyncStream<Int>.makeStream(bufferingPolicy: .bufferingNewest(1))
        var task: Task<Void, Never>?
        var ocr: Task<String?, Never>?
        var sendKey: FinishAndSendKey = .none
        var issue: String?
        var saved = false
        var progress: DictationProgress?
        var canceled = false
        var stopRequested = false
        var onStop: CheckedContinuation<Void, Never>?

        init(_ row: Transcription, mode: VoiceMessagesModel) {
            self.row = row
            self.mode = mode
            accountKey = mode.customModel.apiKey
            previousStatus = row.transcriptionStatus
        }
    }

    private unowned let engine: VoiceInkEngine
    private var context: ModelContext { engine.modelContext }
    private var current: Job?
    private var jobs: [Job] = []
    private var watchdog: Task<Void, Never>?

    init(_ engine: VoiceInkEngine) { self.engine = engine }

    func toggle(send: Bool) async {
        switch engine.recordingState {
        case .idle, .transcribing: await start()
        case .starting: current?.stopRequested = true
        case .recording: await stop(send: send)
        default: break
        }
    }

    private func start() async {
        let row = Transcription(text: "", duration: 0)
        let job = Job(row, mode: VoiceMessagesAccount.shared.model)
        let url = RecordingReserve.folder.appendingPathComponent(row.id.uuidString + ".wav")
        engine.activeRecordingStartID = row.id
        current = job
        engine.recordingState = .starting
        do {
            try RecordingReserve.checkSpace()
            guard await AVCaptureDevice.requestAccess(for: .audio) else { throw Recorder.RecorderError.couldNotStartRecording }
            guard !job.canceled else { throw CancellationError() }
            job.ocr = ScreenCaptureService.dictateContext()
            try await engine.recorder.startRecording(toOutputFile: url)
            engine.recordedFile = url
            row.audioFileURL = url.absoluteString
            row.transcriptionModelName = job.mode.customModel.displayName
            context.insert(row)
            job.saved = persist()
            let reader = try FileHandle(forReadingFrom: url)
            enqueue(job, live: reader)
            engine.recordingState = .recording
            if job.canceled { job.task?.cancel() }
            if job.canceled || job.stopRequested { await stop(send: false); return }
            SoundManager.shared.playStartSound()
            watch(job)
        } catch {
            job.ocr?.cancel()
            if FileManager.default.fileExists(atPath: url.path) {
                if engine.recordedFile == url { await engine.recorder.stopRecording() }
                if row.modelContext == nil { context.insert(row) }
                repair(row, url)
                row.transcriptionStatus = TranscriptionStatus.failed.rawValue
                job.saved = persist()
            }
            if !job.canceled {
                let reason = (error as NSError).code == NSFileWriteOutOfSpaceError
                    ? dictateText("Not enough disk space.", "На диске мало места.")
                    : dictateText("Couldn’t start recording. Check your microphone and permissions.", "Не удалось начать запись. Проверьте микрофон и доступ к нему.")
                if row.duration > 0 { notify(job, reason) }
                else { NotificationManager.shared.showNotification(title: reason, type: .error) }
            }
            await clearCapture()
        }
    }

    private func watch(_ job: Job) {
        watchdog = Task {
            var last = 0
            var changed = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, self.current === job else { return }
                guard let recorder = self.engine.recorder.recorder else {
                    job.issue = dictateText("Microphone disconnected.", "Пропал сигнал микрофона.")
                    await self.stop(send: false)
                    return
                }
                let count = recorder.sampleCount
                if count != last {
                    job.updates.continuation.yield(count)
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
        guard let job = current, engine.recordingState == .recording, let url = engine.recordedFile else { return }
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
        if row.duration == 0 { job.issue = dictateText("No readable audio.", "Не удалось прочитать запись.") }
        if job.issue != nil { row.transcriptionStatus = TranscriptionStatus.failed.rawValue }
        else if job.canceled { row.transcriptionStatus = TranscriptionStatus.canceled.rawValue }
        job.saved = persist()
        if let issue = job.issue {
            job.ocr?.cancel()
            job.task?.cancel()
            notify(job, issue)
        } else if !job.saved {
            notify(job, dictateText("History unavailable.", "История недоступна."))
        }
        if row.duration > 0 { archive(row, url) }
        else { RecordingReserve.prepare() }
        job.updates.continuation.yield(Int((row.duration * 16000).rounded()))
        job.updates.continuation.finish()
        await clearCapture()
    }

    private func clearCapture() async {
        current?.onStop?.resume()
        current?.onStop = nil
        current = nil
        engine.activeRecordingStartID = nil
        engine.recordedFile = nil
        await updatePanel()
    }

    private func updatePanel() async {
        guard current == nil else { return }
        let pending = jobs.contains { !$0.canceled && $0.issue == nil }
        engine.recordingState = pending ? .transcribing : .idle
        if !pending { await engine.recorderUIManager?.dismissRecorderPanel() }
    }

    func cancel() async {
        guard let job = current ?? jobs.first(where: { !$0.canceled && $0.issue == nil }) else { return }
        job.canceled = true
        job.ocr?.cancel()
        job.task?.cancel()
        if job === current { await stop(send: false) }
        else { await updatePanel() }
    }

    func retry(_ row: Transcription, mode: VoiceMessagesModel, resume: Bool = false) {
        guard row.availableHistoryAudioURL != nil, current?.row !== row,
              !jobs.contains(where: { $0.row.id == row.id && !$0.canceled && $0.issue == nil }) else { return }
        let job = Job(row, mode: mode)
        if resume, row.progress?.model == mode.rawValue { job.progress = row.progress }
        row.transcriptionStatus = TranscriptionStatus.pending.rawValue
        job.saved = persist()
        enqueue(job, live: nil)
        if current == nil {
            engine.recordingState = .transcribing
            (engine.recorderUIManager as? RecorderUIManager)?.isRecorderPanelVisible = true
        }
    }

    private func enqueue(_ job: Job, live: FileHandle?) {
        let previous = jobs.last?.task
        jobs.append(job)
        job.task = Task {
            await previous?.value
            var stream = DictationStream(mode: job.mode, resume: job.progress, manual: live == nil,
                                          accountKey: job.accountKey, ocr: job.ocr) { progress in
                job.progress = progress
                job.row.chunkState = try JSONEncoder().encode(progress)
                if job.previousStatus != TranscriptionStatus.completed.rawValue { job.row.text = progress.text }
                try self.context.save()
            }
            var failure: Error?
            do {
                try Task.checkCancellation()
                if let live { try await stream.live(live, updates: job.updates.stream) }
                else if let url = job.row.availableHistoryAudioURL { try await stream.replay(url) }
                else { throw CocoaError(.fileNoSuchFile) }
            } catch {
                failure = error
            }
            // A network error must never stop the microphone or release the FIFO early.
            if self.current === job {
                await withCheckedContinuation { job.onStop = $0 }
            }
            if !job.row.isDeleted, job.row.modelContext != nil,
               !self.jobs.contains(where: { $0 !== job && $0.row === job.row && !$0.canceled && $0.issue == nil }) {
                await self.complete(job, error: failure, paste: live != nil)
            }
            job.ocr?.cancel()
            job.ocr = nil
            self.jobs.removeAll { $0 === job }
            job.task = nil
            await self.updatePanel()
        }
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
            guard job.issue == nil, !job.canceled else { return }
            if let error {
                let reason: String
                if let api = error as? VoiceMessagesAPIError { reason = api.localizedDescription }
                else if let network = error as? URLError, [.cannotConnectToHost, .cannotFindHost, .notConnectedToInternet, .dnsLookupFailed].contains(network.code) {
                    reason = dictateText("You’re offline. Try again when you reconnect.", "Нет связи. Попробуйте ещё раз, когда появится интернет.")
                } else {
                    reason = dictateText("Couldn’t get the text. Minutes may have been used.", "Не удалось получить текст. Минуты могли списаться.")
                }
                notify(job, reason)
            } else {
                NotificationManager.shared.showNotification(title: dictateText("No voice detected", "Речь не обнаружена"), type: .info, duration: 2)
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
        if job.saved { NotificationCenter.default.post(name: .transcriptionCompleted, object: row) }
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
