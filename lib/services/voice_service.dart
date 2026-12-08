import 'package:flutter_tts/flutter_tts.dart';
import 'package:speech_to_text/speech_to_text.dart';

class VoiceService {
  final SpeechToText _speech = SpeechToText();
  final FlutterTts _tts = FlutterTts();
  bool _initialized = false;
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
    await _tts.setLanguage('en-US');
    await _tts.awaitSpeakCompletion(true);
    await _tts.setSpeechRate(0.48);
    await _tts.setPitch(1.0);
    return _initialized;
  }

  bool get isListening => _speech.isListening;

  Future<bool> listen({
    required void Function(String words, bool isFinal) onResult,
    void Function(double level)? onSoundLevel,
  }) async {
    final ready = await initialize();
    if (!ready) return false;

    await _speech.listen(
      onResult: (result) => onResult(
        result.recognizedWords,
        result.finalResult,
      ),
      onSoundLevelChange: onSoundLevel,
      listenFor: const Duration(seconds: 45),
      pauseFor: const Duration(seconds: 3),
      listenOptions: SpeechListenOptions(
        partialResults: true,
        cancelOnError: true,
        contextualPhrases: const ['TIVA', 'TIVA AI'],
      ),
    );

    // Wait briefly for Android to report that recognition has started.
    for (var attempt = 0; attempt < 20; attempt++) {
      if (_speech.isListening) return true;
      await Future.delayed(const Duration(milliseconds: 100));
    }

    return _speech.isListening;
  }

  Future<void> stopListening() => _speech.stop();

  Future<void> speak(String text) async {
    if (text.trim().isEmpty) return;
    await initialize();
    await _tts.stop();
    await _tts.speak(text);
  }

  Future<void> stopSpeaking() => _tts.stop();

  Future<void> dispose() async {
    await _speech.cancel();
    await _tts.stop();
  }
}
