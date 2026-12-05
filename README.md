# TIVA AI — Flutter Android source

## Stage 6 additions
- Fixed primary navigation so Home, Chat, Voice, Fun and More select the correct destination.
- Added a More hub for Memory, Projects and Settings.
- Added a Settings screen with locally saved display-name, haptic and voice-reply preferences.
- Added a clear-data action with confirmation; it removes local chat history and memory notes.
- Updated the header status to say “Local app” rather than implying the AI backend is connected.

## Existing foundations
Native Flutter UI, chat HTTP connector, local chat history, user-managed memory, speech-to-text and text-to-speech integrations, four AI response modes, and a Python local gateway to Ollama.

## Setup
Install Flutter/Android SDK. From project root:
```bash
flutter create --platforms=android .
flutter pub get
flutter analyze
```
Start Ollama and the Python backend as described in `backend/README.md`. Run with:
```bash
flutter run --dart-define=TIVA_API_BASE_URL=http://YOUR_SERVER_LAN_IP:8765
```
For Android Emulator use `http://10.0.2.2:8765`.

## Current limitations
- Voice mode depends on Android speech services and installed TTS engine; must be tested on target device.
- Voice mode is turn-based (speech-to-text -> AI request -> spoken reply), not continuous full-duplex audio.
- Memory capture asks for confirmation; notes remain local but are sent to the configured backend with chat requests.
- Research mode does not browse the live internet.
- Settings preferences are stored locally; haptic and global voice-reply preferences are not yet wired into all app controls.
- No APK build or real Ollama model response has been verified in this sandbox.
- Authentication, encrypted storage, HTTPS production hosting, data export/backup, conversation session management and signed release remain future work.
