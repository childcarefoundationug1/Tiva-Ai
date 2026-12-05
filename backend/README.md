# TIVA local AI backend

Development gateway for a local Ollama model; standard-library Python only.

1. Install Ollama on a capable computer.
2. Run `ollama pull qwen2.5:0.5b`.
3. Start the server from this folder:
```bash
TIVA_MODEL=qwen2.5:0.5b python3 server.py
```
4. Check `http://127.0.0.1:8765/health`.

Run Flutter with:
```bash
flutter run --dart-define=TIVA_API_BASE_URL=http://YOUR_SERVER_LAN_IP:8765
```
Android Emulator: `http://10.0.2.2:8765`. A physical phone needs a reachable server IP on the same local network.

The app can send user-managed memory notes with messages. Notes are stored in SharedPreferences and are not encrypted or synced. Do not store passwords or secrets. This unauthenticated development server must not be exposed directly to the public internet. Production requires HTTPS, authentication, rate limiting, privacy controls and server-side secret management. No paid provider fallback is configured.
