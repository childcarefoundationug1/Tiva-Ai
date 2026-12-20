import 'dart:async';
import 'dart:convert';

import 'package:just_audio/just_audio.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;
import 'package:speech_to_text/speech_to_text.dart';

class VoiceService {
  static const String _baseUrl = String.fromEnvironment(
    'TIVA_API_BASE_URL',
    defaultValue: '',
  );

  final SpeechToText _speech = SpeechToText();
  final AudioPlayer _player = AudioPlayer();
  final http.Client _client = http.Client();

  bool _initialized = false;
  int _speechGeneration = 0;
  Completer<void>? _speechAbort;

  void Function(String message)? onRecognitionError;
  void Function(String status)? onRecognitionStatus;

  Future<bool> initialize() async {
    if (_initialized) return true;

    _initialized = await _speech.initialize(
      onStatus: (status) {
        onRecognitionStatus?.call(status);
      },
      onError: (error) {
        onRecognitionError?.call(error.errorMsg);
      },
    );

    return _initialized;
  }

  bool get isListening => _speech.isListening;

  Future<bool> listen({
    required void Function(String words, bool isFinal) onResult,
    void Function(double level)? onSoundLevel,
    bool continuous = false,
  }) async {
    final ready = await initialize();
    if (!ready) return false;

    await _speech.listen(
      onResult: (result) =>
          onResult(result.recognizedWords, result.finalResult),
      onSoundLevelChange: onSoundLevel,
      listenFor: continuous
          ? const Duration(hours: 1)
          : const Duration(seconds: 45),
      pauseFor: continuous
          ? const Duration(seconds: 30)
          : const Duration(seconds: 3),
      listenOptions: SpeechListenOptions(
        partialResults: true,
        cancelOnError: true,
        contextualPhrases: const ['TIVA', 'TIVA AI'],
      ),
    );

    for (var attempt = 0; attempt < 20; attempt++) {
      if (_speech.isListening) return true;
      await Future.delayed(const Duration(milliseconds: 100));
    }

    return _speech.isListening;
  }

  Future<void> stopListening() => _speech.stop();

  Uri _ttsEndpoint() {
    final base = _baseUrl.trim();
    final uri = Uri.tryParse(base);

    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      throw Exception('TIVA Cloud API must use a valid HTTPS address.');
    }

    return uri.resolve('/v1/tts');
  }

  Future<void> speak(String text) async {
    final spokenText = text.trim();
    if (spokenText.isEmpty) return;

    await stopSpeaking();

    final generation = ++_speechGeneration;
    final abort = Completer<void>();
    _speechAbort = abort;
    var playbackCompleted = false;

    try {
      final user = FirebaseAuth.instance.currentUser;
      if (user == null) {
        throw Exception('Please sign in to your TIVA AI account first.');
      }

      final token = await user.getIdToken();
      if (token == null || token.isEmpty) {
        throw Exception('Could not obtain your authentication token.');
      }

      if (generation != _speechGeneration) return;

      final request =
          http.AbortableRequest(
              'POST',
              _ttsEndpoint(),
              abortTrigger: abort.future,
            )
            ..headers.addAll({
              'Content-Type': 'application/json',
              'Accept': 'audio/mpeg',
              'Authorization': 'Bearer $token',
            })
            ..body = jsonEncode({'text': spokenText});

      final streamed = await _client
          .send(request)
          .timeout(const Duration(seconds: 40));

      if (generation != _speechGeneration) return;

      if (streamed.statusCode != 200) {
        final responseBytes = await streamed.stream.toBytes().timeout(
          const Duration(seconds: 40),
        );

        String message = 'TIVA speech generation failed.';

        try {
          final decoded = jsonDecode(utf8.decode(responseBytes));
          if (decoded is Map && decoded['error'] is String) {
            message = decoded['error'] as String;
          }
        } catch (_) {
          // Keep the fallback message for non-JSON responses.
        }

        throw Exception(message);
      }

      final contentType = streamed.headers['content-type'] ?? '';
      if (!contentType.toLowerCase().contains('audio/mpeg')) {
        throw Exception('TIVA returned an unsupported speech format.');
      }

      if (generation != _speechGeneration) return;

      final source = _TtsStreamAudioSource();

      // Receive audio chunks progressively from Edge TTS.
      final producer = source.addStream(streamed.stream);

      // Surface an early stream failure before configuring the player.
      // This waits for only the first chunk, never the complete MP3.
      await source.waitForFirstChunk();

      await _player
          .setAudioSource(source, preload: false)
          .timeout(const Duration(seconds: 40));

      if (generation != _speechGeneration) return;

      // Playback starts while Edge TTS is still producing later chunks.
      await _player.play();

      await producer;
      playbackCompleted = true;
    } finally {
      if (generation == _speechGeneration) {
        if (!playbackCompleted && !abort.isCompleted) {
          abort.complete();
          try {
            await _player.stop();
          } catch (_) {
            // Preserve the original speech-generation or playback error.
          }
        }

        _speechAbort = null;
      }
    }
  }

  Future<void> stopSpeaking() async {
    _speechGeneration++;

    final abort = _speechAbort;
    _speechAbort = null;

    if (abort != null && !abort.isCompleted) {
      abort.complete();
    }

    await _player.stop();
  }

  Future<void> dispose() async {
    await _speech.cancel();
    await stopSpeaking();
    await _player.dispose();
    _client.close();
  }
}

/// Streams Edge TTS MP3 chunks directly into just_audio.
// ignore: experimental_member_use
class _TtsStreamAudioSource extends StreamAudioSource {
  final StreamController<List<int>> _controller = StreamController<List<int>>();

  final Completer<void> _firstChunk = Completer<void>();

  Future<void> addStream(Stream<List<int>> input) async {
    try {
      await for (final chunk in input) {
        if (chunk.isEmpty) continue;
        if (_controller.isClosed) break;

        _controller.add(chunk);

        if (!_firstChunk.isCompleted) {
          _firstChunk.complete();
        }
      }

      if (!_firstChunk.isCompleted) {
        _firstChunk.completeError(
          Exception('TIVA received an empty speech response.'),
        );
      }

      if (!_controller.isClosed) {
        _controller.close();
      }
    } catch (error, stackTrace) {
      if (!_firstChunk.isCompleted) {
        _firstChunk.completeError(error, stackTrace);
      }

      if (!_controller.isClosed) {
        _controller.addError(error, stackTrace);
        await _controller.close();
      }
    }
  }

  Future<void> waitForFirstChunk() {
    return _firstChunk.future.timeout(const Duration(seconds: 40));
  }

  @override
  // ignore: experimental_member_use
  Future<StreamAudioResponse> request([int? start, int? end]) async {
    if (start != null || end != null) {
      throw UnsupportedError(
        'TIVA speech streaming does not support byte ranges.',
      );
    }

    await waitForFirstChunk();

    // ignore: experimental_member_use
    return StreamAudioResponse(
      sourceLength: null,
      contentLength: null,
      offset: null,
      rangeRequestsSupported: false,
      stream: _controller.stream,
      contentType: 'audio/mpeg',
    );
  }
}
