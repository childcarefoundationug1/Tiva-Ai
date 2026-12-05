# TIVA AI — Flutter Android source

## Stage 7 — Glass UI and conversation management
- Added a reusable translucent glass surface with backdrop blur, reflective highlights, fine borders and soft cyan/purple glow.
- Applied the glass treatment to the app shell, top bar, bottom navigation, home dashboard, chat composer, message bubbles, feature cards, memory, settings and More screens.
- Added multiple independent conversations with automatic local saving after user messages and AI replies.
- Added conversation history with search, reopen, rename, individual delete and a new-conversation action.
- Added a one-time migration from Stage 6's single saved chat into the new conversation store.
- Bounded local storage to the latest 60 conversations and 100 messages per conversation.
- Updated the GitHub Actions build actions to current major versions to reduce Node.js 20 deprecation warnings.

## Existing foundations
Native Flutter Android UI, chat HTTP connector, user-controlled local memory, speech-to-text and text-to-speech integrations, four AI response modes, and a Python gateway to Ollama.

## Setup
From the project root:
```bash
flutter pub get
flutter analyze --no-fatal-infos
flutter test
flutter build apk --release
```

For the remote Android build, run the GitHub Actions workflow `android-apk.yml`. The APK is uploaded as an Actions artifact. A version tag `v*` also triggers the configured GitHub Release step.

## Important limitations — not yet production complete
- AI replies require the Python backend and a configured model/provider. The APK build passing does not prove that an AI backend is reachable.
- On a physical phone, configure `TIVA_API_BASE_URL` to a reachable backend address. The default `10.0.2.2` is for the Android Emulator only.
- Voice depends on Android speech services and installed TTS; it is turn-based, not continuous full-duplex audio.
- Research mode does not browse the live internet.
- Memory and conversation history are stored locally using SharedPreferences. They are not encrypted, account-synced, or backed up in this development build.
- No account/authentication system, encrypted database, cloud sync, export/import, or production HTTPS service is included.
- Projects is still a placeholder screen.
- A successful build and a successful installation do not replace device testing of every feature.
