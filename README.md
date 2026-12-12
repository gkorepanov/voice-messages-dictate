<div align="center">
  <img src="VoiceInk/Assets.xcassets/AppIcon.appiconset/256-mac.png" width="160" height="160" />
  <h1>Voice Messages Dictate</h1>
  <p>Dictation for macOS powered by <a href="https://t.me/my_voice_messages_bot">@my_voice_messages_bot</a>. Press a key, speak, and the text appears in any app.</p>

  [![License](https://img.shields.io/badge/License-GPL%20v3-blue.svg)](LICENSE)
  ![Platform](https://img.shields.io/badge/platform-macOS%2015%2B%20·%20Apple%20Silicon-brightgreen)
</div>

---

## How to use

1. Download the latest `VoiceMessagesDictate-*.dmg` from [Releases](https://github.com/gkorepanov/voice-messages-dictate/releases). Open the disk image and double-click the app to install it in Applications.
2. Choose **Connect Telegram**. Check that the six digits on your Mac match the code in Telegram, then confirm in the bot. You can also enter a bot API key manually.
3. Allow Microphone and Accessibility. Click the practice field and dictate a short phrase. Finish setup when the text appears.
4. Put the cursor where you want the text. Hold **Right Option** to speak, or tap once to start and again to stop. You can change the shortcut and microphone on the dashboard.

### Adding to a dictation

Press the shortcut again while **Transcribing…** is visible to keep talking. The app saves the extra audio in the same recording and pastes the combined text once. Only the last stop determines whether to send with Enter or ⌘Enter. Keep the intended field focused until the text arrives.

Long recordings are transcribed in the background. After five minutes of audio, Dictate looks for the longest pause in the last minute. Each new five-minute window starts at the actual cut. The full audio stays in History. If a request fails after a successful part, **Continue** processes the remainder. **Try with** starts over and can use more minutes. Cost estimates can differ from actual usage, especially for recordings with long quiet sections.

### Models and minutes

The dashboard lists the models available to your account, shows how much you can dictate with the selected model, and links to **Top Up** in Telegram. The standard choices are

- **⚡ fast** — an hour of audio in about 35 seconds, the same model as in the bot. Uses minutes 1 to 1.
- **🧠 smart** — close to 100% accuracy for complex technical dictation and AI agents. Uses minutes 6 times faster.

### Context and privacy

Models that support context receive the transcript of earlier parts of the same dictation. **Use active window text (OCR)** is off by default. When enabled for a compatible model, your Mac reads the active window once at the start. Only recognized text is sent as screen context. The app creates no screenshot file. Clipboard contents are excluded from transcription context. The default paste method temporarily uses the clipboard.

## Based on VoiceInk

This app is a modified version of [VoiceInk](https://github.com/Beingpax/VoiceInk) 2.30 by Prakash Joshi Pax, licensed under the [GNU GPL v3](LICENSE). This repository is licensed under the same terms, and the full source of every release is published here.

### Changes from VoiceInk

- Voice Messages branding, icons, colors and Russian localization.
- The Voice Messages API provides transcription, localized model descriptions and your minute balance.
- The sidebar contains Dashboard, Account, History, Audio Settings and Settings. Modes, AI models, Dictionary, Transcribe Audio and licensing pages are hidden (the code is still there, see `VoiceMessages.simplifiedUI` and `VoiceMessages.hiddenPages` in [`VoiceMessages.swift`](VoiceInk/VoiceMessages/VoiceMessages.swift)).
- Guided account setup, permission checks and a practice dictation.
- Transcripts are returned as recognized, without filler-word filtering.
- Before upload, pauses longer than 2 seconds are shortened to 1 second (0.5 s next to each side of speech), so dictation uses fewer minutes, and the audio is encoded as AAC at 32 kbit/s, about 8× smaller than the recorded WAV. Speech is found on-device with [Silero VAD](https://github.com/snakers4/silero-vad) (MIT) via [FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache 2.0); the recording in History stays complete. Audio is captured in a recoverable WAV and archived locally as M4A.
- The app is ~27 MB instead of ~170 MB: debug symbols are stripped, and the hidden on-device AI enhancement and local transcription engines are not shipped (see `scripts/vm-build.sh`).
- Updates and announcements come from this repository.

## Building

Requires Xcode 26 on an Apple Silicon Mac.

```sh
./scripts/vm-build.sh       # app in .local-build/Build/Products/Release (signing: see the script header)
./scripts/vm-icons.sh       # re-render icons from design/*.svg (needs librsvg)
./scripts/vm-release.sh 1.2 # signed release + appcast entry (see the script header)
```

The API is available at `ru-api.voicebot.avatarify.ai` and `gl-api.voicebot.avatarify.ai`. Balance and catalog requests use the fastest available region. Telegram sign-in can start in either region. Polling stays on the server that issued the code. Audio uploads only switch regions on a connection setup failure. A timeout or HTTP 5xx can occur after processing, so Dictate avoids automatically repeating the upload.

To pin a region for testing, run the following command.

```sh
defaults write ai.avatarify.VoiceMessagesDictate VoiceMessagesAPIBaseURL https://gl-api.voicebot.avatarify.ai
```

See [BUILDING.md](BUILDING.md) for VoiceInk's general build notes.
