import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../services/ai_service.dart';
import '../services/local_store.dart';
import '../services/voice_service.dart';
import '../services/live_voice_service.dart';

enum VoiceState { idle, listening, thinking, speaking }

class VoiceScreen extends StatefulWidget {
  final List<Map<String, String>> initialMessages;
  final String mode;
  final Future<void> Function(List<Map<String, String>> messages)?
  onMessagesChanged;

  const VoiceScreen({
    super.key,
    this.initialMessages = const [],
    this.mode = 'companion',
    this.onMessagesChanged,
  });

  @override
  State<VoiceScreen> createState() => _VoiceScreenState();
}

class _VoiceScreenState extends State<VoiceScreen>
    with SingleTickerProviderStateMixin {
  final AudioPlayer _liveOpeningPlayer = AudioPlayer();
  int _liveOpeningChimeGeneration = 0;
  final VoiceService voice = VoiceService();
  final LiveVoiceService liveVoice = LiveVoiceService();
  StreamSubscription<Map<String, dynamic>>? _liveVoiceEvents;
  final AiService ai = AiService();
  final LocalStore store = LocalStore();
  late final AnimationController _orbController;

  VoiceState state = VoiceState.idle;
  String transcript = '';
  String reply = '';
  String? error;
  double soundLevel = 0;
  bool autoSpeak = true;
  bool busy = false;
  bool liveConversation = false;
  bool _liveStartRequested = false;
  bool _microphoneMuted = false;
  int _ordinaryListenGeneration = 0;
  DateTime? _lastLiveSoundDiagnosticAt;
  Completer<void>? _liveResponseAbort;
  bool _liveResponseCancelled = false;

  Timer? _liveSilenceTimer;
  Timer? _liveRestartTimer;

  Future<void> _microphoneQueue = Future<void>.value();
  Future<void> _liveLifecycleQueue = Future<void>.value();

  Future<T> _runLiveLifecycle<T>(
    Future<T> Function() operation,
  ) {
    final completer = Completer<T>();

    _liveLifecycleQueue = _liveLifecycleQueue.then((_) async {
      try {
        completer.complete(await operation());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });

    return completer.future;
  }

  Future<T> _runMicrophoneOperation<T>(
    Future<T> Function() operation,
  ) {
    final completer = Completer<T>();

    _microphoneQueue = _microphoneQueue.then((_) async {
      try {
        completer.complete(await operation());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });

    return completer.future;
  }

  String _liveCommitted = '';
  String _liveCurrent = '';

  int _liveRecoveryAttempts = 0;
  int _liveListenGeneration = 0;

  bool _liveTurnSubmitted = false;
  bool _liveFinalizing = false;
  bool _liveSpeechNotified = false;
  bool _liveRestartInProgress = false;
  bool _liveListenerReady = false;
  int _liveSessionGeneration = 0;
  DateTime? _lastLiveSttLevelDiagnosticAt;

  final TextEditingController draftController = TextEditingController();
  final List<Map<String, String>> voiceMessages = [];

  @override
  void initState() {
    super.initState();

    voice.onRecognitionError = (message) {
      debugPrint(
        'TIVA_STT_ERROR at=${DateTime.now().toIso8601String()} '
        'message=$message ready=$_liveListenerReady '
        'listening=${voice.isListening} '
        'finalizing=$_liveFinalizing submitted=$_liveTurnSubmitted',
      );

      if (!mounted ||
          !liveConversation ||
          _microphoneMuted ||
          _liveFinalizing ||
          !_liveListenerReady) {
        return;
      }

      _liveListenerReady = false;
      _commitLiveCurrent();

      if (_combinedLiveTranscript().isNotEmpty) {
        _scheduleLiveEndpoint();
        return;
      }

      if (mounted) {
        setState(() {
          soundLevel = 0;
          error = 'Reconnecting speech recognition...';
        });
      }

      _scheduleLiveRestart(
        responseControl:
            liveVoice.hasActiveResponse && !liveVoice.isResponsePaused,
      );
    };

    voice.onRecognitionStatus = (status) {
      debugPrint(
        'TIVA_STT_STATUS at=${DateTime.now().toIso8601String()} '
        'status=$status ready=$_liveListenerReady '
        'listening=${voice.isListening} '
        'finalizing=$_liveFinalizing submitted=$_liveTurnSubmitted',
      );

      if (status.toLowerCase() != 'done' ||
          !mounted ||
          !liveConversation ||
          _microphoneMuted ||
          !_liveListenerReady ||
          voice.isListening ||
          (_liveTurnSubmitted && !liveVoice.hasActiveResponse) ||
          _liveFinalizing) {
        return;
      }

      _liveListenerReady = false;
      _commitLiveCurrent();

      if (_combinedLiveTranscript().isNotEmpty) {
        _scheduleLiveEndpoint();
        return;
      }

      _scheduleLiveRestart(
        responseControl:
            liveVoice.hasActiveResponse && !liveVoice.isResponsePaused,
      );
    };

    _orbController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    )..repeat();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) startLiveConversation();
    });
    _liveVoiceEvents = liveVoice.events.listen(_handleLiveVoiceEvent);

    voiceMessages.addAll(
      widget.initialMessages.map(
        (message) => Map<String, String>.from(message),
      ),
    );
  }

  @override
  void dispose() {
    _liveSilenceTimer?.cancel();
    _liveRestartTimer?.cancel();
    _liveStartRequested = false;
    _liveSessionGeneration++;
    _liveListenGeneration++;
    _ordinaryListenGeneration++;
    _liveListenerReady = false;
    liveConversation = false;
    _liveOpeningChimeGeneration++;

    _cancelLiveResponse();
    _liveVoiceEvents?.cancel();

    unawaited(
      _runLiveLifecycle<void>(() async {
        // Finish pending microphone operations before disposing speech.
        try {
          await _runMicrophoneOperation(
            () => voice.stopListening(),
          );
        } catch (_) {}

        // Both services own asynchronous audio resources.
        try {
          await voice.dispose();
        } catch (_) {}

        try {
          await liveVoice.dispose();
        } catch (_) {}

        // Dispose the opening player only after queued startup work finishes.
        try {
          await _liveOpeningPlayer.stop();
        } catch (_) {}

        try {
          await _liveOpeningPlayer.dispose();
        } catch (_) {}
      }).catchError((Object _) {}),
    );
    _orbController.dispose();
    draftController.dispose();
    ai.close();
    super.dispose();
  }

  String get status {
    switch (state) {
      case VoiceState.idle:
        return 'READY TO TALK';
      case VoiceState.listening:
        return 'LISTENING TO YOU';
      case VoiceState.thinking:
        return 'TIVA IS THINKING';
      case VoiceState.speaking:
        return 'TIVA IS SPEAKING';
    }
  }

  void _handleLiveVoiceEvent(Map<String, dynamic> event) {
    if (!mounted || !liveConversation) return;

    final type = event['type'] as String?;

    switch (type) {
      case 'ready':
        // A WebSocket handshake is not proof that Android recording started.
        setState(() {
          state = VoiceState.thinking;
          error = null;
          soundLevel = 0;
        });
        break;

      case 'microphone.started':
        // Recorder startup alone does not prove audio reached the server.
        setState(() {
          state = VoiceState.thinking;
          soundLevel = 0;
          error = null;
        });
        break;

      case 'microphone.capture.active':
        debugPrint(
          'TIVA_LIVE_MIC_CAPTURE '
          'bytes=${event['firstChunkBytes']} '
          'rms=${event['rms']}',
        );
        break;

      case 'microphone.frames.received':
        debugPrint(
          'TIVA_LIVE_PCM_SERVER frames=${event['framesReceived']} '
          'captureMs=${event['captureMs']}',
        );
        // The server has accepted valid microphone frames.
        if (liveVoice.isConnected) {
          setState(() {
            state = VoiceState.listening;
            error = null;
          });
        }
        break;

      case 'microphone.uplink.sent':
        debugPrint(
          'TIVA_LIVE_PCM_UPLINK frames=${event['framesSent']} '
          'chunks=${event['chunks']}',
        );
        break;

      case 'microphone.level':
        final now = DateTime.now();
        if (_lastLiveSoundDiagnosticAt == null ||
            now.difference(_lastLiveSoundDiagnosticAt!).inMilliseconds >=
                1000) {
          _lastLiveSoundDiagnosticAt = now;
          debugPrint(
            'TIVA_LIVE_MIC_RMS rms=${event['rms']} '
            'level=${event['level']}',
          );
        }

        final level = event['level'];
        if (level is num) {
          final nextLevel = level.toDouble().clamp(0.0, 1.0).toDouble();
          if ((nextLevel - soundLevel).abs() >= 0.008) {
            setState(() => soundLevel = nextLevel);
          }
        }
        break;

      case 'input.speech.started':
        debugPrint('TIVA_LIVE_SERVER_SPEECH_STARTED rms=${event['rms']}');
        setState(() {
          state = VoiceState.listening;
          error = null;
        });
        break;

      case 'input.speech.ended':
        setState(() {
          state = VoiceState.thinking;
          soundLevel = 0;
        });
        break;

      case 'transcript.empty':
        setState(() {
          error = 'I did not catch that. Please try speaking again.';
          state = liveVoice.isConnected
              ? VoiceState.listening
              : VoiceState.idle;
        });
        break;

      case 'playback.paused':
        _liveTurnSubmitted = false;
        _liveSpeechNotified = false;
        setState(() {
          state = VoiceState.listening;
        });
        _scheduleLiveRestart();
        break;

      case 'playback.resumed':
        setState(() {
          state = VoiceState.speaking;
          error = null;
        });
        _scheduleLiveRestart(responseControl: true);
        break;

      case 'microphone.stopped':
        setState(() {
          soundLevel = 0;
          state = VoiceState.thinking;
          error = 'Microphone stopped. TIVA is attempting to reconnect it.';
        });
        break;

      case 'microphone.error':
        setState(() {
          soundLevel = 0;
          error =
              'TIVA could not access the microphone. Check microphone permission and try again.';
          state = VoiceState.idle;
        });
        break;

      case 'transcript.final':
        final text = event['text'];
        if (text is String && text.trim().isNotEmpty) {
          setState(() {
            transcript = text.trim();
            error = null;
          });
        }
        break;

      case 'response.started':
        setState(() {
          state = VoiceState.thinking;
          reply = '';
        });
        _scheduleLiveRestart(responseControl: true);
        break;

      case 'audio.playing':
        setState(() {
          state = VoiceState.speaking;
        });
        break;

      case 'response.completed':
        // Generation is complete, but audio playback may still be active.
        setState(() {
          state = VoiceState.speaking;
          soundLevel = 0;
        });
        break;

      case 'response.playback_completed':
      case 'response.cancelled':
      case 'playback.interrupted':
        _liveTurnSubmitted = false;
        _liveSpeechNotified = false;
        setState(() {
          state = VoiceState.listening;
          soundLevel = 0;
        });
        _scheduleLiveRestart();
        break;

      case 'response.error':
        _liveTurnSubmitted = false;
        _liveSpeechNotified = false;
        setState(() {
          error =
              'TIVA could not complete the response. Please try again.';
          state = liveVoice.isConnected && !_microphoneMuted
              ? VoiceState.listening
              : VoiceState.idle;
        });
        _scheduleLiveRestart();
        break;

      case 'error':
      case 'voice.error':
        setState(() {
          error =
              'TIVA Live Voice encountered a problem. Please reconnect and try again.';
          state = liveVoice.isConnected && !_microphoneMuted
              ? VoiceState.listening
              : VoiceState.idle;
        });
        break;

      case 'disconnected':
        if (liveConversation) {
          // Prevent pending callbacks from restarting a disconnected session.
          _liveSilenceTimer?.cancel();
          _liveRestartTimer?.cancel();
          _liveSilenceTimer = null;
          _liveRestartTimer = null;

          _liveListenGeneration++;
          _liveListenerReady = false;
          _liveFinalizing = false;

          setState(() {
            state = VoiceState.idle;
            soundLevel = 0;
            error =
                'TIVA Live Voice disconnected. End the call and reconnect to continue.';
          });

          // Stop Android recognition without discarding the partial transcript.
          unawaited(
            _runMicrophoneOperation(
              () => voice.stopListening(),
            ).catchError((Object _) {}),
          );
        }
        break;
    }
  }

  String _normalizeLiveSpeech(String value) {
    return value
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  bool _isLiveControlCommand(String value) {
    final command = _normalizeLiveSpeech(value);

    return RegExp(
      r'^(please )?(wait|hold on|pause|stop|continue|go on|carry on|resume)( please)?$',
    ).hasMatch(command);
  }

  bool _isLikelyTivaEcho(String recognizedWords) {
    if (!liveVoice.isPlaying ||
        _isLiveControlCommand(recognizedWords)) {
      return false;
    }

    final current = liveVoice.currentSentenceText;
    if (current == null || current.trim().isEmpty) return false;

    final heard = _normalizeLiveSpeech(recognizedWords);
    final spoken = _normalizeLiveSpeech(current);
    if (heard.isEmpty || spoken.isEmpty) return false;

    final heardWords = heard.split(' ');
    final spokenWords = spoken.split(' ');

    if (heardWords.length < 3 ||
        spokenWords.length < 3 ||
        heardWords.length > spokenWords.length) {
      return false;
    }

    var matchingWords = 0;

    for (var start = 0;
        start <= spokenWords.length - heardWords.length;
        start++) {
      var consecutiveMatches = 0;

      for (var index = 0; index < heardWords.length; index++) {
        if (heardWords[index] != spokenWords[start + index]) {
          break;
        }
        consecutiveMatches++;
      }

      if (consecutiveMatches > matchingWords) {
        matchingWords = consecutiveMatches;
      }
    }

    final matchRatio = matchingWords / heardWords.length;
    return matchRatio >= 0.80;
  }

  String _combinedLiveTranscript() {
    return '$_liveCommitted $_liveCurrent'
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  String _mergeLiveText(String existing, String incoming) {
    final oldText = existing.replaceAll(RegExp(r'\s+'), ' ').trim();
    final newText = incoming.replaceAll(RegExp(r'\s+'), ' ').trim();

    if (oldText.isEmpty) return newText;
    if (newText.isEmpty) return oldText;
    if (oldText == newText) return oldText;
    if (oldText.endsWith(newText)) return oldText;
    if (newText.startsWith(oldText)) return newText;
    if (oldText.startsWith(newText)) return oldText;

    final oldWords = oldText.split(' ');
    final newWords = newText.split(' ');

    final maxOverlap = oldWords.length < newWords.length
        ? oldWords.length
        : newWords.length;

    for (var overlap = maxOverlap; overlap > 0; overlap--) {
      final oldTail = oldWords.sublist(oldWords.length - overlap);
      final newHead = newWords.sublist(0, overlap);

      if (oldTail.join(' ').toLowerCase() == newHead.join(' ').toLowerCase()) {
        return [...oldWords, ...newWords.sublist(overlap)].join(' ');
      }
    }

    return '$oldText $newText';
  }

  void _commitLiveCurrent() {
    if (_liveCurrent.trim().isEmpty) return;

    _liveCommitted = _mergeLiveText(_liveCommitted, _liveCurrent);

    _liveCurrent = '';
  }

  void _scheduleLiveEndpoint() {
    _liveSilenceTimer?.cancel();

    if (!liveConversation ||
        _microphoneMuted ||
        (_liveTurnSubmitted && !liveVoice.hasActiveResponse) ||
        _liveFinalizing) {
      return;
    }

    // Android may emit a final recognition segment before the user
    // has finished speaking. Use the same silence window for both.
    const endpointDelay = Duration(milliseconds: 1600);
    final sessionGeneration = _liveSessionGeneration;

    debugPrint(
      'TIVA_ENDPOINT_SCHEDULED at=${DateTime.now().toIso8601String()} '
      'delayMs=${endpointDelay.inMilliseconds} '
      'transcriptChars=${_combinedLiveTranscript().length} '
      'session=$sessionGeneration',
    );

    _liveSilenceTimer = Timer(endpointDelay, () async {
      debugPrint(
        'TIVA_ENDPOINT_FIRED at=${DateTime.now().toIso8601String()} '
        'transcriptChars=${_combinedLiveTranscript().length} '
        'session=$sessionGeneration currentSession=$_liveSessionGeneration '
        'ready=$_liveListenerReady listening=${voice.isListening}',
      );

      if (!mounted ||
          !liveConversation ||
          sessionGeneration != _liveSessionGeneration ||
          _microphoneMuted ||
          (_liveTurnSubmitted && !liveVoice.hasActiveResponse) ||
          _liveFinalizing) {
        return;
      }

      _liveFinalizing = true;
      _liveRestartTimer?.cancel();
      _liveRestartTimer = null;

      String? stopError;
      try {
        _liveListenerReady = false;
        await _runMicrophoneOperation(() => voice.stopListening());
      } catch (e) {
        stopError = e.toString();
      }

      if (!mounted ||
          !liveConversation ||
          sessionGeneration != _liveSessionGeneration ||
          _microphoneMuted) {
        if (sessionGeneration == _liveSessionGeneration) {
          _liveFinalizing = false;
        }
        return;
      }

      // Capture the final Android recognition result before invalidating
      // this listener's generation.
      _commitLiveCurrent();
      final completeMessage = _combinedLiveTranscript().trim();

      if (completeMessage.isEmpty) {
        _liveFinalizing = false;

        if (stopError != null && mounted) {
          setState(() {
            error = 'TIVA could not finish capturing your speech. Please try speaking again.';
          });
        }

        _scheduleLiveRestart();
        return;
      }

      _liveTurnSubmitted = true;
      _liveSpeechNotified = false;
      ++_liveListenGeneration;

      _liveCommitted = '';
      _liveCurrent = '';

      setState(() {
        transcript = completeMessage;
        soundLevel = 0;
        error = null;
        state = VoiceState.thinking;
      });

      var submissionSucceeded = false;
      try {
        await liveVoice.submitTranscript(completeMessage);
        submissionSucceeded = true;
      } catch (e) {
        if (sessionGeneration == _liveSessionGeneration &&
            mounted &&
            liveConversation) {
          draftController.text = completeMessage;

          setState(() {
            transcript = completeMessage;
            error = 'TIVA could not send your voice message. Check your connection and try again.';
          });
        }
      } finally {
        // Only the session that submitted this turn may finalize it.
        if (sessionGeneration == _liveSessionGeneration) {
          _liveFinalizing = false;

          // A successful send is not proof that TIVA has finished playback.
          if (!submissionSucceeded &&
              mounted &&
              liveConversation &&
              !_microphoneMuted) {
            _liveTurnSubmitted = false;
            _liveSpeechNotified = false;
            _scheduleLiveRestart();
          } else if (submissionSucceeded &&
              liveVoice.hasActiveResponse &&
              mounted &&
              liveConversation &&
              !_microphoneMuted) {
            _liveSpeechNotified = false;
            _scheduleLiveRestart(
              responseControl: !liveVoice.isResponsePaused,
            );
          }
        }
      }
    });
  }

  void _scheduleLiveRestart({bool responseControl = false}) {
    if (!mounted ||
        !liveConversation ||
        _microphoneMuted ||
        _liveRestartInProgress ||
        (_liveTurnSubmitted &&
            !(responseControl && liveVoice.hasActiveResponse)) ||
        _liveFinalizing) {
      return;
    }

    _liveRestartTimer?.cancel();
    final sessionGeneration = _liveSessionGeneration;

    debugPrint(
      'TIVA_MIC_RESTART_SCHEDULED at=${DateTime.now().toIso8601String()} '
      'responseControl=$responseControl '
      'ready=$_liveListenerReady listening=${voice.isListening} '
      'submitted=$_liveTurnSubmitted session=$sessionGeneration',
    );

    _liveRestartTimer = Timer(const Duration(milliseconds: 500), () async {
      _liveRestartTimer = null;

      debugPrint(
        'TIVA_MIC_RESTART_FIRED at=${DateTime.now().toIso8601String()} '
        'responseControl=$responseControl '
        'ready=$_liveListenerReady listening=${voice.isListening} '
        'submitted=$_liveTurnSubmitted session=$sessionGeneration '
        'currentSession=$_liveSessionGeneration',
      );

      if (!mounted ||
          !liveConversation ||
          sessionGeneration != _liveSessionGeneration ||
          _microphoneMuted ||
          _liveRestartInProgress ||
          (_liveTurnSubmitted &&
              !(responseControl && liveVoice.hasActiveResponse)) ||
          _liveFinalizing) {
        return;
      }

      _liveRestartInProgress = true;

      try {
        ++_liveListenGeneration;
        _liveListenerReady = false;
        await _runMicrophoneOperation(() => voice.stopListening());

        if (!mounted ||
            !liveConversation ||
            sessionGeneration != _liveSessionGeneration ||
            _microphoneMuted ||
            (_liveTurnSubmitted &&
                !(responseControl && liveVoice.hasActiveResponse)) ||
            _liveFinalizing) {
          return;
        }

        _liveSpeechNotified = false;
        await listenForLiveTurn(allowResponseControl: responseControl);
      } catch (e) {
        if (mounted && liveConversation && !_microphoneMuted) {
          setState(() {
            error = 'TIVA is reconnecting to speech recognition.';
            soundLevel = 0;
          });
        }
      } finally {
        _liveRestartInProgress = false;
      }
    });
  }

  Future<void> listenForLiveTurn({bool allowResponseControl = false}) async {
    if (!mounted ||
        !liveConversation ||
        _microphoneMuted ||
        (_liveTurnSubmitted &&
            !(allowResponseControl && liveVoice.hasActiveResponse)) ||
        _liveFinalizing) {
      return;
    }

    _liveRestartTimer?.cancel();
    _liveRestartTimer = null;

    final generation = ++_liveListenGeneration;
    _liveListenerReady = false;

    if (mounted) {
      setState(() {
        state =
            allowResponseControl &&
                liveVoice.hasActiveResponse &&
                !liveVoice.isResponsePaused
            ? VoiceState.speaking
            : VoiceState.listening;
        transcript = _combinedLiveTranscript();
        soundLevel = 0;
        error = null;
      });
    }

    try {
      final started = await _runMicrophoneOperation<bool>(() async {
        if (!mounted ||
            !liveConversation ||
            _microphoneMuted ||
            generation != _liveListenGeneration) {
          return false;
        }

        return voice.listen(
        onResult: (words, isFinal) {
          if (!mounted ||
              !liveConversation ||
              _microphoneMuted ||
              (_liveTurnSubmitted && !liveVoice.hasActiveResponse) ||
              generation != _liveListenGeneration) {
            return;
          }

          final clean = words.replaceAll(RegExp(r'\s+'), ' ').trim();

          if (clean.isNotEmpty && _isLikelyTivaEcho(clean)) {
            debugPrint(
              'TIVA_ECHO_IGNORED chars=${clean.length} '
              'response=${liveVoice.hasActiveResponse}',
            );
            return;
          }

          debugPrint(
            'TIVA_STT_RESULT at=${DateTime.now().toIso8601String()} '
            'final=$isFinal chars=${clean.length} '
            'ready=$_liveListenerReady '
            'listening=${voice.isListening} '
            'submitted=$_liveTurnSubmitted '
            'response=${liveVoice.hasActiveResponse}',
          );

          if (clean.isNotEmpty) {
            if (!_liveSpeechNotified) {
              _liveSpeechNotified = true;
              liveVoice.notifySpeechStarted();
            }

            _liveCurrent = clean;
            if (!_liveFinalizing) {
              _scheduleLiveEndpoint();
            }
          }

          if (isFinal && clean.isNotEmpty) {
            _commitLiveCurrent();
          }

          if (mounted) {
            setState(() {
              transcript = _combinedLiveTranscript();
              state = VoiceState.listening;
            });
          }

        },
        continuous: true,
        onSoundLevel: (level) {
          if (!mounted ||
              !liveConversation ||
              generation != _liveListenGeneration) {
            return;
          }

          final now = DateTime.now();
          final lastDiagnostic = _lastLiveSttLevelDiagnosticAt;

          if (lastDiagnostic == null ||
              now.difference(lastDiagnostic).inMilliseconds >= 500) {
            _lastLiveSttLevelDiagnosticAt = now;

            debugPrint(
              'TIVA_STT_SOUND_LEVEL '
              'at=${now.toIso8601String()} '
              'level=${level.toStringAsFixed(2)} '
              'response=${liveVoice.hasActiveResponse} '
              'paused=${liveVoice.isResponsePaused} '
              'speechNotified=$_liveSpeechNotified',
            );
          }

          setState(() {
            soundLevel = ((level + 2) / 12).clamp(0.0, 1.0).toDouble();
          });
        },
        );
      });

      if (!started &&
          mounted &&
          liveConversation &&
          generation == _liveListenGeneration) {
        _liveRecoveryAttempts++;

        if (_liveRecoveryAttempts <= 4) {
          _scheduleLiveRestart();
        } else {
          setState(() {
            state = VoiceState.idle;
            error = 'Speech recognition is unavailable. Check Android speech services.';
          });
        }
      } else if (started &&
          mounted &&
          liveConversation &&
          !_microphoneMuted &&
          generation == _liveListenGeneration) {
        _liveListenerReady = true;
        _liveRecoveryAttempts = 0;
      }
    } catch (e) {
      if (!mounted || generation != _liveListenGeneration) return;

      _liveRecoveryAttempts++;

      if (_liveRecoveryAttempts <= 4) {
        _scheduleLiveRestart();
      } else {
        setState(() {
          state = VoiceState.idle;
          error = 'TIVA could not start speech recognition. Check microphone permission and Android speech services.';
        });
      }
    }
  }

  Future<void> _playLiveOpeningChime() async {
    final generation = ++_liveOpeningChimeGeneration;

    try {
      await _liveOpeningPlayer.play(
        AssetSource('audio/tiva_live_open.wav'),
      );

      if (!mounted ||
          generation != _liveOpeningChimeGeneration ||
          !liveConversation) {
        await _liveOpeningPlayer.stop();
        return;
      }

      await Future<void>.delayed(
        const Duration(milliseconds: 820),
      );
    } catch (e) {
      debugPrint('TIVA opening chime unavailable: $e');
    }
  }

  Future<void> startLiveConversation() async {
    if (!mounted ||
        busy ||
        liveConversation ||
        _liveStartRequested) {
      return;
    }

    // Record the request before queueing so an immediate Stop can cancel it.
    _liveStartRequested = true;

    await _runLiveLifecycle<void>(() async {
      if (!mounted ||
          busy ||
          liveConversation ||
          !_liveStartRequested) {
        return;
      }

      _ordinaryListenGeneration++;

      _liveSilenceTimer?.cancel();
      _liveRestartTimer?.cancel();
      _liveSessionGeneration++;
      final sessionGeneration = _liveSessionGeneration;

      _liveCommitted = '';
      _liveCurrent = '';
      _liveRecoveryAttempts = 0;
      _liveTurnSubmitted = false;
      _liveFinalizing = false;
      _liveSpeechNotified = false;
      _liveListenGeneration++;
      _liveListenerReady = false;

      _liveStartRequested = false;

      setState(() {
        liveConversation = true;
        _microphoneMuted = false;
        error = null;
        transcript = '';
        reply = '';
        soundLevel = 0;
        state = VoiceState.thinking;
      });

      try {
        await _playLiveOpeningChime();

        if (!mounted ||
            !liveConversation ||
            sessionGeneration != _liveSessionGeneration) {
          return;
        }

        await liveVoice.connect();

        if (!mounted ||
            !liveConversation ||
            sessionGeneration != _liveSessionGeneration) {
          return;
        }

        await listenForLiveTurn();
      } catch (e) {
        if (!mounted ||
            !liveConversation ||
            sessionGeneration != _liveSessionGeneration) {
          return;
        }

        setState(() {
          error = 'TIVA Live Voice could not connect. Check your internet connection and try again.';
          state = VoiceState.idle;
        });
      }
    });
  }

  void _cancelLiveResponse() {
    _liveResponseCancelled = true;

    final abort = _liveResponseAbort;
    if (abort != null && !abort.isCompleted) {
      abort.complete();
    }
  }

  Future<void> endLiveConversation() async {
    if (!liveConversation && !_liveStartRequested) return;

    // Cancel a queued start immediately, before waiting for lifecycle ordering.
    _liveStartRequested = false;

    if (liveConversation) {
      setState(() {
        liveConversation = false;
        soundLevel = 0;
        state = VoiceState.idle;
      });
    }

    _liveSilenceTimer?.cancel();
    _liveRestartTimer?.cancel();
    _liveSilenceTimer = null;
    _liveRestartTimer = null;
    _liveSessionGeneration++;
    _liveListenGeneration++;
    _liveListenerReady = false;

    _cancelLiveResponse();
    _liveOpeningChimeGeneration++;

    try {
      await _liveOpeningPlayer.stop();
    } catch (e) {
      debugPrint('TIVA opening chime stop unavailable: $e');
    }

    await _runLiveLifecycle<void>(() async {
      await _runMicrophoneOperation(() => voice.stopListening());
      await liveVoice.disconnect();
      await voice.stopSpeaking();

      _liveCommitted = '';
      _liveCurrent = '';
      _liveTurnSubmitted = false;
      _liveSpeechNotified = false;

      if (mounted) {
        setState(() => state = VoiceState.idle);
      }
    });
  }

  Future<void> toggleLiveMicrophone() async {
    await _runLiveLifecycle<void>(() async {
      if (!mounted ||
          !liveConversation ||
          !liveVoice.isConnected) {
        return;
      }

      final sessionGeneration = _liveSessionGeneration;
      final mute = !_microphoneMuted;

      try {
        if (mute) {
          _liveSilenceTimer?.cancel();
          _liveRestartTimer?.cancel();
          _liveListenGeneration++;
          _liveListenerReady = false;

          await _runMicrophoneOperation(
            () => voice.stopListening(),
          );
        }

        if (!mounted ||
            !liveConversation ||
            sessionGeneration != _liveSessionGeneration) {
          return;
        }

        await liveVoice.setMuted(mute);

        if (!mounted ||
            !liveConversation ||
            sessionGeneration != _liveSessionGeneration) {
          return;
        }

        setState(() {
          _microphoneMuted = mute;
          soundLevel = 0;
          error = null;
          state = mute ? VoiceState.idle : VoiceState.listening;
        });

        if (!mute) {
          _liveTurnSubmitted = false;
          _liveSpeechNotified = false;
          await listenForLiveTurn();
        }
      } catch (e) {
        if (!mounted ||
            !liveConversation ||
            sessionGeneration != _liveSessionGeneration) {
          return;
        }

        setState(() {
          error = 'TIVA could not change the microphone setting. Please try again.';
        });
      }
    });
  }

  Future<void> toggleMicrophone() async {
    if (busy) return;

    if (state == VoiceState.listening) {
      // Invalidate pending ordinary recognition callbacks before stopping.
      _ordinaryListenGeneration++;

      await _runMicrophoneOperation(() => voice.stopListening());
      if (mounted) {
        setState(() {
          state = VoiceState.idle;
          soundLevel = 0;
        });
      }
      return;
    }

    final ordinaryGeneration = ++_ordinaryListenGeneration;

    setState(() {
      error = null;
      transcript = '';
      draftController.clear();
      reply = '';
      soundLevel = 0;
      state = VoiceState.listening;
    });

    try {
      final started = await _runMicrophoneOperation<bool>(() async {
        if (!mounted ||
            state != VoiceState.listening ||
            liveConversation ||
            ordinaryGeneration != _ordinaryListenGeneration) {
          return false;
        }

        return voice.listen(
          onResult: (words, isFinal) {
            if (!mounted ||
                liveConversation ||
                ordinaryGeneration != _ordinaryListenGeneration) {
              return;
            }

            setState(() {
              transcript = words;
              draftController.value = TextEditingValue(
                text: words,
                selection: TextSelection.collapsed(offset: words.length),
              );
              if (isFinal) {
                state = VoiceState.idle;
                soundLevel = 0;
              }
            });

            if (isFinal) {
              unawaited(
                _runMicrophoneOperation(() async {
                  // Recheck ownership when this queued stop actually runs.
                  if (ordinaryGeneration != _ordinaryListenGeneration ||
                      liveConversation) {
                    return;
                  }
                  await voice.stopListening();
                }).catchError((Object _) {}),
              );
            }
          },
          onSoundLevel: (level) {
            if (!mounted ||
                liveConversation ||
                ordinaryGeneration != _ordinaryListenGeneration) {
              return;
            }

            setState(() {
              soundLevel = ((level + 2) / 12).clamp(0.0, 1.0).toDouble();
            });
          },
        );
      });

      if (!started &&
          mounted &&
          !liveConversation &&
          ordinaryGeneration == _ordinaryListenGeneration &&
          state == VoiceState.listening) {
        setState(() {
          state = VoiceState.idle;
          error = 'Microphone unavailable. Check microphone permission and Android speech services.';
        });
      }
    } catch (e) {
      if (mounted &&
          !liveConversation &&
          ordinaryGeneration == _ordinaryListenGeneration) {
        setState(() {
          state = VoiceState.idle;
          error = 'TIVA could not start the microphone. Check microphone permission and try again.';
        });
      }
    }
  }

  Future<void> processMessage(String text, {bool liveTurn = false}) async {
    final message = text.trim();
    if (!mounted || busy || message.isEmpty) return;

    setState(() {
      busy = true;
      state = VoiceState.thinking;
      transcript = message;
      reply = '';
      error = null;
      soundLevel = 0;
    });

    final abortController = liveTurn ? Completer<void>() : null;

    if (liveTurn) {
      _liveResponseCancelled = false;
      _liveResponseAbort = abortController;
    }

    final responseBuffer = StringBuffer();

    try {
      final memories = await store.loadMemories();

      voiceMessages.add({'role': 'user', 'content': message});

      await widget.onMessagesChanged?.call(
        voiceMessages.map((item) => Map<String, String>.from(item)).toList(),
      );

      final messages = voiceMessages
          .map((item) => Map<String, String>.from(item))
          .toList();

      await for (final fragment in ai.sendMessageStream(
        messages,
        memories: memories,
        mode: widget.mode,
        abortTrigger: abortController?.future,
      )) {
        if (!mounted) return;
        if (liveTurn && _liveResponseCancelled) return;

        responseBuffer.write(fragment);

        setState(() {
          reply = responseBuffer.toString();
        });
      }

      if (liveTurn && _liveResponseCancelled) return;

      final response = responseBuffer.toString().trim();

      if (response.isEmpty) {
        throw AiServiceException(
          'TIVA received an empty response from the AI service.',
        );
      }

      voiceMessages.add({'role': 'assistant', 'content': response});

      await widget.onMessagesChanged?.call(
        voiceMessages.map((item) => Map<String, String>.from(item)).toList(),
      );

      if ((autoSpeak || liveTurn) && response.isNotEmpty) {
        if (liveTurn && _liveResponseCancelled) return;

        setState(() {
          state = VoiceState.speaking;
        });

        await voice.speak(response);
      }

      if (mounted) {
        setState(() {
          reply = response;
          draftController.clear();
          transcript = '';
        });
      }
    } catch (e) {
      if (mounted && !(liveTurn && _liveResponseCancelled)) {
        final serviceError = e is AiServiceException ? e : null;

        setState(() {
          error = serviceError != null && !serviceError.showOriginalMessage
              ? null
              : serviceError?.message ??
                    "TIVA could not complete the response. Please try again.";
        });
      }
    } finally {
      if (liveTurn && identical(_liveResponseAbort, abortController)) {
        _liveResponseAbort = null;
      }

      if (mounted) {
        setState(() {
          busy = false;
          state = liveTurn && liveConversation && !_microphoneMuted
              ? VoiceState.listening
              : VoiceState.idle;
          if (liveTurn) transcript = '';
        });
      }
    }
  }

  Future<void> stopSpeaking() async {
    if (liveConversation && busy) {
      _cancelLiveResponse();
      await voice.stopSpeaking();
      return;
    }

    await voice.stopSpeaking();
    if (mounted) setState(() => state = VoiceState.idle);
  }

  @override
  Widget build(BuildContext context) {
    final isListening = state == VoiceState.listening;
    final isSpeaking = state == VoiceState.speaking;
    final isThinking = state == VoiceState.thinking;
    final active = !_microphoneMuted &&
        (isListening || isSpeaking || isThinking);

    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(
          children: [
            const Padding(
              padding: EdgeInsets.only(top: 22),
              child: Text(
                'TIVA',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 4,
                ),
              ),
            ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final orbSize = (constraints.maxWidth * 0.64)
                      .clamp(190.0, 250.0)
                      .toDouble();

                  return Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      SizedBox(
                        width: orbSize,
                        height: orbSize,
                        child: _buildVoiceOrb(orbSize),
                      ),
                      const SizedBox(height: 34),
                      SizedBox(
                        width: constraints.maxWidth * 0.78,
                        height: 62,
                        child: _buildLiveWaveform(active: active),
                      ),
                      const SizedBox(height: 22),
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 250),
                        child: Text(
                          _microphoneMuted
                              ? 'MICROPHONE OFF'
                              : isListening
                                  ? 'LISTENING'
                                  : isSpeaking
                                      ? 'TIVA IS SPEAKING'
                                      : isThinking
                                          ? 'THINKING'
                                          : 'READY',
                          key: ValueKey(
                            '$_microphoneMuted-${state.name}',
                          ),
                          style: const TextStyle(
                            color: Color(0xFFAAAAAA),
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 2.4,
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 34),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _buildSvgVoiceControl(
                    label: _microphoneMuted ? 'UNMUTE' : 'MUTE',
                    svg: _microphoneMuted
                        ? '''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><path d="M12 2a3 3 0 0 0-3 3v6a3 3 0 0 0 6 0V5a3 3 0 0 0-3-3Z" fill="none" stroke="#FFFFFF" stroke-width="1.8"/><path d="M5 10v1a7 7 0 0 0 14 0v-1M12 18v4m-4 0h8" fill="none" stroke="#FFFFFF" stroke-width="1.8" stroke-linecap="round"/></svg>'''
                        : '''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><path d="M12 2a3 3 0 0 0-3 3v6a3 3 0 0 0 6 0V5a3 3 0 0 0-3-3Z" fill="none" stroke="#FFFFFF" stroke-width="1.8"/><path d="M5 10v1a7 7 0 0 0 14 0v-1M12 18v4m-4 0h8" fill="none" stroke="#FFFFFF" stroke-width="1.8" stroke-linecap="round"/><path d="m3 3 18 18" fill="none" stroke="#FFFFFF" stroke-width="1.8" stroke-linecap="round"/></svg>''',
                    background: const Color(0xFF181818),
                    foreground: Colors.white,
                    onTap: toggleLiveMicrophone,
                  ),
                  const SizedBox(width: 52),
                  _buildSvgVoiceControl(
                    label: 'END CALL',
                    svg: '''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><path d="M3 14c5-4 13-4 18 0l-2.5 4a1.5 1.5 0 0 1-2 .5l-2.5-1.5a1.5 1.5 0 0 1-.7-1.4l.2-1.3a15 15 0 0 0-5 0l.2 1.3a1.5 1.5 0 0 1-.7 1.4l-2.5 1.5a1.5 1.5 0 0 1-2-.5L3 14Z" fill="none" stroke="#FFFFFF" stroke-width="1.8" stroke-linejoin="round"/></svg>''',
                    background: const Color(0xFFFF4058),
                    foreground: Colors.white,
                    onTap: () async {
                      await endLiveConversation();
                      if (mounted) Navigator.of(context).pop();
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildVoiceOrb(double size) {
    return AnimatedBuilder(
      animation: _orbController,
      builder: (context, child) {
        final t = _orbController.value * 2 * math.pi;

        return Center(
          child: SizedBox(
            width: size,
            height: size,
            child: Container(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.black,
                border: Border.all(
                  color: const Color(0xFF292929),
                  width: 1.2,
                ),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF9B43FF).withOpacity(0.18),
                    blurRadius: 42,
                    spreadRadius: 2,
                  ),
                ],
              ),
              padding: EdgeInsets.all(size * 0.055),
              child: ClipOval(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    // Deep colour base.
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: RadialGradient(
                          colors: [
                            Color(0xFF251044),
                            Color(0xFF080516),
                            Colors.black,
                          ],
                        ),
                      ),
                    ),

                    // Moving red and magenta colour field.
                    Align(
                      alignment: Alignment(
                        math.sin(t) * 0.55,
                        math.cos(t * 0.8) * 0.55,
                      ),
                      child: _buildRainbowCloud(
                        size * 0.95,
                        const [
                          Color(0xFFFF3158),
                          Color(0xAAFF3158),
                          Colors.transparent,
                        ],
                      ),
                    ),

                    // Moving blue and cyan colour field.
                    Align(
                      alignment: Alignment(
                        math.sin(t + 2.1) * 0.55,
                        math.cos(t * 0.9 + 1.4) * 0.55,
                      ),
                      child: _buildRainbowCloud(
                        size * 0.95,
                        const [
                          Color(0xFF28C9FF),
                          Color(0xAA6655FF),
                          Colors.transparent,
                        ],
                      ),
                    ),

                    // Moving green and violet colour field.
                    Align(
                      alignment: Alignment(
                        math.cos(t * 0.75 + 2.8) * 0.55,
                        math.sin(t * 0.85 + 2.0) * 0.55,
                      ),
                      child: _buildRainbowCloud(
                        size * 0.95,
                        const [
                          Color(0xFF42F58D),
                          Color(0xAACF48FF),
                          Colors.transparent,
                        ],
                      ),
                    ),

                    // Fixed glass-like lighting.
                    DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: RadialGradient(
                          center: const Alignment(-0.35, -0.4),
                          radius: 0.9,
                          colors: [
                            Colors.white.withOpacity(0.18),
                            Colors.white.withOpacity(0.025),
                            Colors.black.withOpacity(0.38),
                          ],
                          stops: const [0.0, 0.42, 1.0],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildRainbowCloud(double size, List<Color> colors) {
    return IgnorePointer(
      child: SizedBox(
        width: size,
        height: size,
        child: DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: RadialGradient(
              radius: 0.72,
              colors: colors,
              stops: const [0.0, 0.48, 1.0],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLiveWaveform({required bool active}) {
    return AnimatedBuilder(
      animation: _orbController,
      builder: (context, child) {
        final amplitude = active
            ? 0.35 + soundLevel.abs().clamp(0.0, 1.0).toDouble()
            : 0.12;

        return Row(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: List.generate(43, (index) {
            final position = index / 42;
            final wave = 0.5 +
                0.5 * math.sin(
                  (index * 0.72) + (_orbController.value * 6.283),
                );

            final envelope = 0.25 +
                (0.75 *
                    (1 - (position - 0.5).abs() * 1.65)
                        .clamp(0.0, 1.0));

            final height = (5 + wave * 43 * envelope * amplitude)
                .clamp(3.0, 52.0)
                .toDouble();

            final color = HSVColor.fromAHSV(
              1.0,
              285 - (position * 285),
              0.78,
              active ? 1.0 : 0.35,
            ).toColor();

            return Expanded(
              child: Center(
                child: Container(
                  width: 2.5,
                  height: height,
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius: BorderRadius.circular(8),
                    boxShadow: active
                        ? [
                            BoxShadow(
                              color: color.withOpacity(0.35),
                              blurRadius: 5,
                            ),
                          ]
                        : null,
                  ),
                ),
              ),
            );
          }),
        );
      },
    );
  }

  Widget _buildSvgVoiceControl({
    required String label,
    required String svg,
    required Color background,
    required Color foreground,
    required VoidCallback onTap,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Material(
          color: background,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(
              width: 56,
              height: 56,
              child: Center(
                child: SvgPicture.string(
                  svg,
                  width: 22,
                  height: 22,
                  colorFilter: ColorFilter.mode(
                    foreground,
                    BlendMode.srcIn,
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 9),
        Text(
          label,
          style: const TextStyle(
            color: Color(0xFF999999),
            fontSize: 9,
            fontWeight: FontWeight.w700,
            letterSpacing: 1.3,
          ),
        ),
      ],
    );
  }

}
