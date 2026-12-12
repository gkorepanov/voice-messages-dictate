import Foundation
import SwiftUI

@MainActor
class SoundManager: ObservableObject {
    static let shared = SoundManager()

    private let playbackEngine = SoundPlaybackEngine()

    private init() {
        setupSounds()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(reloadCustomSounds),
            name: NSNotification.Name("CustomSoundsChanged"),
            object: nil
        )
    }

    private func setupSounds() {
        let customSoundManager = CustomSoundManager.shared
        playbackEngine.setup(
            defaultStartURL: customSoundManager.builtInSoundURL(for: .start),
            defaultStopURL: customSoundManager.builtInSoundURL(for: .stop),
            errorURL: Bundle.main.url(forResource: "softError", withExtension: "wav"),
            customStartURL: customSoundManager.getCustomSoundURL(for: .start),
            customStopURL: customSoundManager.getCustomSoundURL(for: .stop)
        )
    }

    @objc private func reloadCustomSounds() {
        setupSounds()
    }

    private func tap() {
        if UserDefaults.standard.bool(forKey: "dictationHaptics") {
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        }
    }

    func playStartSound() {
        tap()
        let sounds = CustomSoundManager.shared
        guard sounds.isSoundEnabled(for: .start) else { return }
        playbackEngine.playStartSound(level: sounds.volume(for: .start))
    }

    func playStopSound() {
        tap()
        let sounds = CustomSoundManager.shared
        guard sounds.isSoundEnabled(for: .stop) else { return }
        playbackEngine.playStopSound(level: sounds.volume(for: .stop))
    }

    func stopErrorSound() {
        playbackEngine.stopErrorSound()
    }

    func playErrorSound() {
        let sounds = CustomSoundManager.shared
        guard sounds.hasAnyRecordingSoundEnabled else { return }
        // Error feedback follows the Stop volume, or Start's when Stop is off.
        let type: CustomSoundManager.SoundType = sounds.isSoundEnabled(for: .stop) ? .stop : .start
        playbackEngine.playErrorSound(level: sounds.volume(for: type))
    }
}
