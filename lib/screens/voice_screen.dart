import 'dart:async';
import 'package:flutter/material.dart';

import '../services/ai_service.dart';
import '../services/local_store.dart';
import '../services/voice_service.dart';
import '../services/live_voice_service.dart';
import '../theme/tiva_theme.dart';

enum VoiceState { idle, listening, thinking, speaking }

class VoiceScreen extends StatefulWidget {
  final List<Map<String, String>> initialMessages;
  final String mode;
  final Future<void> Function(List<Map<String, String>> messages)? onMessagesChanged;

  const VoiceScreen({
    super.key,
    this.initialMessages = const [],
    this.mode = 'companion',
    this.onMessagesChanged,
  });

  @override
  State<VoiceScreen> createState() => _VoiceScreenState();
}

class _VoiceScreenState extends State<VoiceScreen> with SingleTickerProviderStateMixin {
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
  bool _microphoneMuted = false;
  DateTime? _lastLiveSoundDiagnosticAt;
  Completer<void>? _liveResponseAbort;
  bool _liveResponseCancelled = false;

  Timer? _liveSilenceTimer;
  Timer? _liveRestartTimer;

  String _liveCommitted = '';
  String _liveCurrent = '';

  int _liveRecoveryAttempts = 0;
  int _liveListenGeneration = 0;

  bool _liveTurnSubmitted = false;
  bool _liveFinalizing = false;
  bool _liveSpeechNotified = false;

  final TextEditingController draftController = TextEditingController();
final List<Map<String, String>> voiceMessages = [];

  @override
  void initState() {
    super.initState();

    voice.onRecognitionError = (message) {
      if (!mounted || !liveConversation || _microphoneMuted || _liveFinalizing) return;

      _commitLiveCurrent();

      if (mounted) {
        setState(() {
          soundLevel = 0;
          error = 'Reconnecting speech recognition...';
        });
      }

      _scheduleLiveRestart(
        responseControl: liveVoice.hasActiveResponse &&
            !liveVoice.isResponsePaused,
      );
    };

    voice.onRecognitionStatus = (status) {
      if (status.toLowerCase() != 'done' ||
          !mounted ||
          !liveConversation ||
          _microphoneMuted ||
          (_liveTurnSubmitted && !liveVoice.hasActiveResponse) ||
          _liveFinalizing) {
        return;
      }

      _commitLiveCurrent();
      _scheduleLiveRestart(
        responseControl: liveVoice.hasActiveResponse &&
            !liveVoice.isResponsePaused,
      );
    };

    _orbController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    )..repeat(reverse: true);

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
    _liveListenGeneration++;

    _cancelLiveResponse();
    _liveVoiceEvents?.cancel();
    unawaited(liveVoice.dispose());
    _orbController.dispose();
    draftController.dispose();
    voice.dispose();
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
            now.difference(_lastLiveSoundDiagnosticAt!).inMilliseconds >= 1000) {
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
        debugPrint(
          'TIVA_LIVE_SERVER_SPEECH_STARTED rms=${event['rms']}',
        );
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
          state = liveVoice.isConnected ? VoiceState.listening : VoiceState.idle;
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
        final message = event['message'];
        setState(() {
          soundLevel = 0;
          error = message is String
              ? message
              : 'TIVA could not access the Android microphone.';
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
        final message = event['message'];
        setState(() {
          error = message is String
              ? message
              : 'TIVA could not complete the response.';
          state = liveVoice.isConnected && !_microphoneMuted
              ? VoiceState.listening
              : VoiceState.idle;
        });
        _scheduleLiveRestart();
        break;

      case 'error':
      case 'voice.error':
        final message = event['message'];
        setState(() {
          error = message is String
              ? message
              : 'TIVA Live Voice encountered an error.';
          state = liveVoice.isConnected && !_microphoneMuted
              ? VoiceState.listening
              : VoiceState.idle;
        });
        break;

      case 'disconnected':
        if (liveConversation) {
          setState(() {
            state = VoiceState.idle;
          });
        }
        break;
    }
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

      if (oldTail.join(' ').toLowerCase() ==
          newHead.join(' ').toLowerCase()) {
        return [
          ...oldWords,
          ...newWords.sublist(overlap),
        ].join(' ');
      }
    }

    return '$oldText $newText';
  }

  void _commitLiveCurrent() {
    if (_liveCurrent.trim().isEmpty) return;

    _liveCommitted = _mergeLiveText(
      _liveCommitted,
      _liveCurrent,
    );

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

    _liveSilenceTimer = Timer(
      const Duration(seconds: 8),
      () async {
        if (!mounted ||
            !liveConversation ||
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
          await voice.stopListening();
        } catch (e) {
          stopError = e.toString();
        }

        if (!mounted || !liveConversation || _microphoneMuted) {
          _liveFinalizing = false;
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
              error = 'Could not finalize speech recognition: $stopError';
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
          draftController.text = completeMessage;

          if (mounted) {
            setState(() {
              transcript = completeMessage;
              error = 'Could not send your message to TIVA: $e';
            });
          }
        } finally {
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
      },
    );
  }

  void _scheduleLiveRestart({bool responseControl = false}) {
    if (!mounted ||
        !liveConversation ||
        _microphoneMuted ||
        (_liveTurnSubmitted &&
            !(responseControl && liveVoice.hasActiveResponse)) ||
        _liveFinalizing) {
      return;
    }

    _liveRestartTimer?.cancel();

    _liveRestartTimer = Timer(
      const Duration(milliseconds: 500),
      () async {
        if (!mounted ||
            !liveConversation ||
            _microphoneMuted ||
            (_liveTurnSubmitted &&
                !(responseControl && liveVoice.hasActiveResponse)) ||
            _liveFinalizing) {
          return;
        }

        ++_liveListenGeneration;
        await voice.stopListening();

        if (!mounted ||
            !liveConversation ||
            _microphoneMuted ||
            (_liveTurnSubmitted &&
                !(responseControl && liveVoice.hasActiveResponse)) ||
            _liveFinalizing) {
          return;
        }

        _liveSpeechNotified = false;
        await listenForLiveTurn(allowResponseControl: responseControl);
      },
    );
  }

  Future<void> listenForLiveTurn({
    bool allowResponseControl = false,
  }) async {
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

    if (mounted) {
      setState(() {
        state = allowResponseControl &&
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
      final started = await voice.listen(
        onResult: (words, isFinal) {
          if (!mounted ||
              !liveConversation ||
              _microphoneMuted ||
              (_liveTurnSubmitted && !liveVoice.hasActiveResponse) ||
              generation != _liveListenGeneration) {
            return;
          }

          final clean = words.replaceAll(RegExp(r'\s+'), ' ').trim();

          // While TIVA is answering, background conversation and partial
          // recognition must never interrupt playback. Only a final,
          // explicit pause command is allowed through.
          final responseInProgress =
              liveVoice.hasActiveResponse && !liveVoice.isResponsePaused;

          if (responseInProgress) {
            final pauseCommand = RegExp(
              r'^(please\s+)?(wait|hold on|pause|stop)(\s+please)?[.!?]*$',
              caseSensitive: false,
            );

            if (!isFinal || !pauseCommand.hasMatch(clean)) {
              if (isFinal) {
                _scheduleLiveRestart(responseControl: true);
              }
              return;
            }
          }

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

          if (isFinal && !_liveFinalizing && !responseInProgress) {
            _scheduleLiveRestart(
              responseControl: liveVoice.hasActiveResponse &&
                  !liveVoice.isResponsePaused,
            );
          }
        },
        continuous: true,
        onSoundLevel: (level) {
          if (!mounted ||
              !liveConversation ||
              generation != _liveListenGeneration) {
            return;
          }

          setState(() {
            soundLevel =
                ((level + 2) / 12).clamp(0.0, 1.0).toDouble();
          });
        },
      );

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
            error =
                'Speech recognition is unavailable. Check Android speech services.';
          });
        }
      } else if (started) {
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
          error = 'Could not start speech recognition: $e';
        });
      }
    }
  }

  Future<void> startLiveConversation() async {
    if (!mounted || busy || liveConversation) return;

    _liveSilenceTimer?.cancel();
    _liveRestartTimer?.cancel();

    _liveCommitted = '';
    _liveCurrent = '';
    _liveRecoveryAttempts = 0;
    _liveTurnSubmitted = false;
    _liveFinalizing = false;
    _liveSpeechNotified = false;
    _liveListenGeneration++;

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
      await liveVoice.connect();

      if (!mounted || !liveConversation) return;

      await listenForLiveTurn();
    } catch (e) {
      if (!mounted) return;

      setState(() {
        error = 'Could not connect to TIVA Live Voice: $e';
        state = VoiceState.idle;
      });
    }
  }

  void _cancelLiveResponse() {
    _liveResponseCancelled = true;

    final abort = _liveResponseAbort;
    if (abort != null && !abort.isCompleted) {
      abort.complete();
    }
  }

  Future<void> endLiveConversation() async {
    if (!liveConversation) return;

    setState(() {
      liveConversation = false;
      soundLevel = 0;
      state = VoiceState.idle;
    });

    _liveSilenceTimer?.cancel();
    _liveRestartTimer?.cancel();
    _liveSilenceTimer = null;
    _liveRestartTimer = null;
    _liveListenGeneration++;

    _cancelLiveResponse();

    await voice.stopListening();
    await liveVoice.disconnect();
    await voice.stopSpeaking();

    _liveCommitted = '';
    _liveCurrent = '';
    _liveTurnSubmitted = false;
    _liveSpeechNotified = false;

    if (mounted) {
      setState(() => state = VoiceState.idle);
    }
  }

  Future<void> toggleLiveMicrophone() async {
    if (!liveConversation || !liveVoice.isConnected) return;

    final mute = !_microphoneMuted;

    try {
      if (mute) {
        _liveSilenceTimer?.cancel();
        _liveRestartTimer?.cancel();
        _liveListenGeneration++;
        await voice.stopListening();
      }

      await liveVoice.setMuted(mute);

      if (!mounted) return;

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
      if (!mounted) return;
      setState(() {
        error = 'Could not change microphone state: $e';
      });
    }
  }

  Future<void> toggleMicrophone() async {
    if (busy) return;

    if (state == VoiceState.listening) {
      await voice.stopListening();
      if (mounted) {
        setState(() {
          state = VoiceState.idle;
          soundLevel = 0;
        });
      }
      return;
    }

    setState(() {
      error = null;
      transcript = '';
      draftController.clear();
      reply = '';
      soundLevel = 0;
      state = VoiceState.listening;
    });

    try {
      final started = await voice.listen(
        onResult: (words, isFinal) {
          if (!mounted) return;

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
            voice.stopListening();
          }
        },
        onSoundLevel: (level) {
          if (!mounted) return;
          setState(() {
            soundLevel = ((level + 2) / 12).clamp(0.0, 1.0).toDouble();
          });
        },
      );

      if (!started && mounted) {
        setState(() {
          state = VoiceState.idle;
          error = 'Microphone unavailable. Check microphone permission and Android speech services.';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          state = VoiceState.idle;
          error = 'Could not start the microphone: $e';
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
        voiceMessages
            .map((item) => Map<String, String>.from(item))
            .toList(),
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
        voiceMessages
            .map((item) => Map<String, String>.from(item))
            .toList(),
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
          error = serviceError != null &&
                  !serviceError.showOriginalMessage
              ? null
              : serviceError?.message ??
                  "Could not complete TIVA's response: $e";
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


  Future<void> _sendLiveDraft() async {
    final message = draftController.text.trim();
    if (message.isEmpty || busy || !liveConversation) return;


    if (!mounted || !liveConversation) return;
    await processMessage(message, liveTurn: true);
  }

  @override
  Widget build(BuildContext context) {
    final isListening = state == VoiceState.listening;
    final isSpeaking = state == VoiceState.speaking;
    final isThinking = state == VoiceState.thinking;

    return Scaffold(
      backgroundColor: TivaColors.background,
      body: SafeArea(
        child: Column(
          children: [
            // Minimal Live Voice header.
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 18, 8),
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'Close Live Voice',
                    onPressed: () async {
                      await endLiveConversation();
                      if (mounted) Navigator.of(context).pop();
                    },
                    icon: const Icon(
                      Icons.keyboard_arrow_down_rounded,
                      size: 30,
                    ),
                  ),
                  const Expanded(
                    child: Column(
                      children: [
                        Text(
                          'TIVA',
                          style: TextStyle(
                            color: TivaColors.text,
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 1.8,
                          ),
                        ),
                        SizedBox(height: 3),
                        Text(
                          'VOICE',
                          style: TextStyle(
                            color: TivaColors.muted,
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 2.2,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 48),
                ],
              ),
            ),

            // Central animated voice visual.
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final orbSize =
                      (constraints.maxWidth * 0.68).clamp(190.0, 270.0).toDouble();

                  return Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Spacer(flex: 2),
                      SizedBox(
                        width: orbSize,
                        height: orbSize,
                        child: _buildVoiceOrb(orbSize),
                      ),
                      const SizedBox(height: 34),
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 250),
                        child: Text(
                          _microphoneMuted
                              ? 'Microphone is off'
                              : isListening
                                  ? 'Listening'
                                  : isThinking
                                      ? 'Thinking'
                                      : isSpeaking
                                          ? 'TIVA is speaking'
                                          : 'Ready to talk',
                          key: ValueKey(
                            '$_microphoneMuted-${state.name}',
                          ),
                          style: const TextStyle(
                            color: TivaColors.text,
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),

                      // Live captions instead of conversation bubbles.
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 30),
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 200),
                          child: _buildLiveCaption(
                            isListening: isListening,
                            isSpeaking: isSpeaking,
                            isThinking: isThinking,
                          ),
                        ),
                      ),
                      const Spacer(flex: 2),
                    ],
                  );
                },
              ),
            ),

            // Compact text input remains available.
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
              child: Container(
                decoration: BoxDecoration(
                  color: TivaColors.surface,
                  borderRadius: BorderRadius.circular(28),
                  border: Border.all(
                    color: TivaColors.muted.withOpacity(0.18),
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: draftController,
                        minLines: 1,
                        maxLines: 3,
                        enabled: !busy,
                        textInputAction: TextInputAction.send,
                        onSubmitted: (_) => _sendLiveDraft(),
                        decoration: const InputDecoration(
                          hintText: 'Message TIVA',
                          border: InputBorder.none,
                          filled: false,
                          contentPadding: EdgeInsets.fromLTRB(18, 12, 8, 12),
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Send message',
                      onPressed: busy ? null : _sendLiveDraft,
                      icon: const Icon(Icons.arrow_upward_rounded),
                      color: TivaColors.mint,
                    ),
                  ],
                ),
              ),
            ),

            // Main voice controls.
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _buildRoundVoiceControl(
                    icon: _microphoneMuted
                        ? Icons.mic_off_rounded
                        : Icons.mic_rounded,
                    label: _microphoneMuted ? 'Unmute' : 'Mute',
                    background: TivaColors.surface2,
                    foreground: TivaColors.text,
                    onTap: toggleLiveMicrophone,
                  ),
                  const SizedBox(width: 54),
                  _buildRoundVoiceControl(
                    icon: Icons.call_end_rounded,
                    label: 'End',
                    background: TivaColors.pink,
                    foreground: Colors.black,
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
        final level = soundLevel.abs().clamp(0.0, 1.0).toDouble();
        final pulse = 1.0 +
            (_orbController.value * 0.045) +
            (state == VoiceState.listening ? level * 0.10 : 0.0);

        return Center(
          child: Transform.scale(
            scale: pulse,
            child: SizedBox(
              width: size,
              height: size,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Container(
                    width: size,
                    height: size,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: TivaColors.mint.withOpacity(0.10),
                        width: 1,
                      ),
                    ),
                  ),
                  Container(
                    width: size * 0.84,
                    height: size * 0.84,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: RadialGradient(
                        colors: [
                          TivaColors.mint.withOpacity(0.20),
                          TivaColors.mint.withOpacity(0.07),
                          TivaColors.background,
                        ],
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: TivaColors.mint.withOpacity(
                            state == VoiceState.idle ? 0.12 : 0.25,
                          ),
                          blurRadius: 45 + (_orbController.value * 18),
                          spreadRadius: 3,
                        ),
                      ],
                    ),
                  ),
                  Container(
                    width: size * 0.57,
                    height: size * 0.57,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: RadialGradient(
                        center: const Alignment(-0.3, -0.35),
                        colors: [
                          const Color(0xFFE0FFF2),
                          TivaColors.mint,
                          const Color(0xFF299D78),
                          const Color(0xFF073D2C),
                        ],
                        stops: const [0.0, 0.28, 0.68, 1.0],
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: TivaColors.mint.withOpacity(0.30),
                          blurRadius: 35,
                          spreadRadius: 2,
                        ),
                      ],
                    ),
                    child: Center(
                      child: Icon(
                        state == VoiceState.speaking
                            ? Icons.graphic_eq_rounded
                            : state == VoiceState.thinking
                                ? Icons.auto_awesome_rounded
                                : Icons.waves_rounded,
                        color: Colors.black.withOpacity(0.75),
                        size: size * 0.19,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildLiveCaption({
    required bool isListening,
    required bool isSpeaking,
    required bool isThinking,
  }) {
    final caption = isListening
        ? transcript.trim()
        : isSpeaking || isThinking
            ? reply.trim()
            : '';

    if (caption.isEmpty) {
      return Text(
        isListening
            ? 'Speak naturally. I’m listening.'
            : isThinking
                ? 'Preparing a response…'
                : isSpeaking
                    ? ' '
                    : 'Start speaking whenever you’re ready.',
        key: const ValueKey('voice-caption-empty'),
        textAlign: TextAlign.center,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          color: TivaColors.muted,
          fontSize: 13,
          height: 1.5,
        ),
      );
    }

    return Text(
      caption,
      key: ValueKey(caption),
      textAlign: TextAlign.center,
      maxLines: 3,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(
        color: TivaColors.muted,
        fontSize: 14,
        height: 1.5,
      ),
    );
  }

  Widget _buildRoundVoiceControl({
    required IconData icon,
    required String label,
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
              width: 66,
              height: 66,
              child: Icon(icon, color: foreground, size: 26),
            ),
          ),
        ),
        const SizedBox(height: 9),
        Text(
          label,
          style: const TextStyle(
            color: TivaColors.muted,
            fontSize: 11,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }

}
