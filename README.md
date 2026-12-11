<div align="center">
  <img src="VoiceInk/Assets.xcassets/AppIcon.appiconset/256-mac.png" width="160" height="160" />
  <h1>Voice Messages Dictate</h1>
  <p>Dictation for macOS powered by <a href="https://t.me/my_voice_messages_bot">@my_voice_messages_bot</a>: press a key, speak, and the text appears in any app.</p>

  [![License](https://img.shields.io/badge/License-GPL%20v3-blue.svg)](LICENSE)
  ![Platform](https://img.shields.io/badge/platform-macOS%2015%2B%20·%20Apple%20Silicon-brightgreen)
</div>

---

## How to use

1. Download the latest `VoiceMessagesDictate-*.dmg` from [Releases](https://github.com/gkorepanov/voice-messages-dictate/releases), open it and double-click the app: it copies itself to Applications and opens.
2. Open the app and tap **Get Key in Telegram**. The bot opens Settings → API with your personal key. Paste it into the app.
3. Allow the microphone and accessibility permissions.
4. Hold **Right Option** while you speak, or press it once to start and again to stop.

Dictation uses the minutes on your Voice Messages balance. The app shows the balance, and the bot sells subscriptions and minute packs.

Two models:

- **⚡ fast**: an hour of audio in about 35 seconds, the same model as in the bot. Uses minutes 1 to 1.
- **🧠 smart**: close to 100% accuracy for complex technical dictation and AI agents. Uses minutes 6 times faster.

## Based on VoiceInk

This app is a modified version of [VoiceInk](https://github.com/Beingpax/VoiceInk) 2.30 by Prakash Joshi Pax, licensed under the [GNU GPL v3](LICENSE). This repository is licensed under the same terms, and the full source of every release is published here.

Changes from VoiceInk:

- Voice Messages branding, icons and colors; Russian localization.
- Transcription goes through the Voice Messages API (`fast` and `smart` models) with your bot key; the app shows your minute balance.
- A simpler interface: Dashboard, Voice Messages, History, Audio Settings and Settings. Modes, AI models, Dictionary, Transcribe Audio and licensing pages are hidden (the code is still there, see `VoiceMessages.simplifiedUI` and `VoiceMessages.hiddenPages` in [`VoiceMessages.swift`](VoiceInk/VoiceMessages/VoiceMessages.swift)).
- A three-step onboarding: key, permissions, try it.
- Transcripts are returned as recognized, without filler-word filtering.
- Before upload, pauses longer than 2 seconds are shortened to 1 second (0.5 s next to each side of speech), so dictation uses fewer minutes, and the audio is encoded as AAC at 32 kbit/s, about 8× smaller than the recorded WAV. Speech is found on-device with [Silero VAD](https://github.com/snakers4/silero-vad) (MIT) via [FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache 2.0); the recording in History stays complete.
- The app is ~27 MB instead of ~170 MB: debug symbols are stripped, and the hidden on-device AI enhancement and local transcription engines are not shipped (see `scripts/vm-build.sh`).
- Updates and announcements come from this repository.

## Building

Requires Xcode 26 on an Apple Silicon Mac.

```sh
./scripts/vm-build.sh       # app in .local-build/Build/Products/Release (signing: see the script header)
./scripts/vm-icons.sh       # re-render icons from design/*.svg (needs librsvg)
./scripts/vm-release.sh 1.2 # signed release + appcast entry (see the script header)
```

The API runs on two servers: `ru-api.voicebot.avatarify.ai` (Russia) and `gl-api.voicebot.avatarify.ai` (everywhere else). Every balance check asks both and keeps the one that answers first; a dictation goes to that server and retries on the other one if it can't be reached or fails with 5xx. `VoiceMessagesAPIBaseURL` in user defaults pins one server or another one for testing:

```sh
defaults write ai.avatarify.VoiceMessagesDictate VoiceMessagesAPIBaseURL https://gl-api.voicebot.avatarify.ai
```

See [BUILDING.md](BUILDING.md) for VoiceInk's general build notes.
