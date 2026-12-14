import 'dart:async';
import 'package:flutter/material.dart';

import '../services/ai_service.dart';
import '../services/local_store.dart';
import '../services/voice_service.dart';
import '../services/live_voice_service.dart';
import '../services/tiva_transcript_normalizer.dart';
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
  bool _liveTurnSubmitted = false;
  Timer? _liveSilenceTimer;
  Timer? _liveRestartTimer;
  DateTime? _lastLiveSoundDiagnosticAt;
  String _liveCommitted = '';
  String _liveCurrent = '';
  int _liveListenGeneration = 0;
  int _liveRecoveryAttempts = 0;
  Completer<void>? _liveResponseAbort;
  bool _liveResponseCancelled = false;
  final TextEditingController draftController = TextEditingController();
final List<Map<String, String>> voiceMessages = [];

  @override
  void initState() {
    super.initState();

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

    voice.onRecognitionError = (message) {
      if (!mounted || !liveConversation || busy) return;

      _commitLiveCurrent();

      setState(() {
        soundLevel = 0;
        error = 'Reconnecting speech recognition...';
      });

      _scheduleLiveRestart();
    };

    voice.onRecognitionStatus = (status) {
      if (status.toLowerCase() != 'done' ||
          !mounted ||
          !liveConversation ||
          _microphoneMuted ||
          busy ||
          _liveTurnSubmitted) {
        return;
      }

      _commitLiveCurrent();
      _scheduleLiveRestart();
    };
  }

  @override
  void dispose() {
    _cancelLiveResponse();
    _liveVoiceEvents?.cancel();
    unawaited(liveVoice.dispose());
    _liveSilenceTimer?.cancel();
    _liveRestartTimer?.cancel();
    _liveListenGeneration++;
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
        setState(() {
          state = VoiceState.listening;
          error = null;
        });
        break;

      case 'microphone.frames.received':
        debugPrint(
          'TIVA_LIVE_PCM_SERVER frames=${event['framesReceived']} '
          'captureMs=${event['captureMs']}',
        );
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
        setState(() {
          state = VoiceState.listening;
        });
        break;

      case 'playback.resumed':
        setState(() {
          state = VoiceState.speaking;
          error = null;
        });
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
        break;

      case 'audio.playing':
        setState(() {
          state = VoiceState.speaking;
        });
        break;

      case 'response.completed':
        setState(() {
          state = VoiceState.listening;
          soundLevel = 0;
        });
        break;

      case 'response.cancelled':
      case 'playback.interrupted':
        setState(() {
          state = VoiceState.listening;
        });
        break;

      case 'error':
      case 'voice.error':
      case 'response.error':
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

  Future<void> startLiveConversation() async {
    if (!mounted || busy || liveConversation) return;

    _liveSilenceTimer?.cancel();
    _liveRestartTimer?.cancel();

    setState(() {
      liveConversation = true;
      error = null;
      transcript = '';
      reply = '';
      soundLevel = 0;
      state = VoiceState.thinking;
    });

    try {
      await liveVoice.connect();

      if (!mounted || !liveConversation) return;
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

    _cancelLiveResponse();
    _liveSilenceTimer?.cancel();
    _liveRestartTimer?.cancel();
    _liveListenGeneration++;
    await liveVoice.disconnect();
    await voice.stopListening();
    await voice.stopSpeaking();

    if (mounted) {
      setState(() => state = VoiceState.idle);
    }
  }

  String _combinedLiveTranscript() {
    final recognizedSpeech = [_liveCommitted, _liveCurrent]
        .where((part) => part.trim().isNotEmpty)
        .join(' ')
        .trim();

    return TivaTranscriptNormalizer.normalize(recognizedSpeech);
  }

  // Merge recognition text while avoiding repeated overlap.
  String _mergeLiveText(String existing, String incoming) {
    final oldText = existing.trim().replaceAll(RegExp(r'\s+'), ' ');
    final newText = incoming.trim().replaceAll(RegExp(r'\s+'), ' ');

    if (oldText.isEmpty) return newText;
    if (newText.isEmpty) return oldText;

    final oldWords = oldText.split(' ');
    final newWords = newText.split(' ');

    if (newText.toLowerCase() == oldText.toLowerCase() ||
        oldText.toLowerCase().endsWith(' ${newText.toLowerCase()}')) {
      return oldText;
    }

    if (newText.toLowerCase().startsWith('${oldText.toLowerCase()} ')) {
      return newText;
    }

    var overlap = 0;
    final maximum = oldWords.length < newWords.length
        ? oldWords.length
        : newWords.length;

    for (var count = 1; count <= maximum; count++) {
      final oldTail = oldWords.skip(oldWords.length - count);
      final newHead = newWords.take(count);

      if (oldTail.join(' ').toLowerCase() ==
          newHead.join(' ').toLowerCase()) {
        overlap = count;
      }
    }

    return [
      oldText,
      ...newWords.skip(overlap),
    ].join(' ');
  }

  // Preserve unfinished speech before recognition restarts.
  void _commitLiveCurrent() {
    final partial = _liveCurrent.trim();
    if (partial.isEmpty) return;

    _liveCommitted = _mergeLiveText(_liveCommitted, partial);
    _liveCurrent = '';
  }

  void _scheduleLiveEndpoint() {
    _liveSilenceTimer?.cancel();
    if (_microphoneMuted || !liveConversation) return;

    // Submit only after 8 uninterrupted seconds without speech activity.
    // Speech activity resets the timer; short pauses and recognition restarts
    // must not discard the accumulated transcript.
    _liveSilenceTimer = Timer(
      const Duration(seconds: 8),
      () async {
        if (!mounted ||
            !liveConversation ||
            _microphoneMuted ||
            busy ||
            _liveTurnSubmitted) {
          return;
        }

        final completeMessage = _combinedLiveTranscript();
        if (completeMessage.isEmpty) return;

        _liveTurnSubmitted = true;
        _liveRestartTimer?.cancel();
        _liveListenGeneration++;

        _liveCommitted = '';
        _liveCurrent = '';

        setState(() {
          transcript = completeMessage;
          soundLevel = 0;
        });

        await voice.stopListening();

        if (mounted && liveConversation) {
          await processMessage(completeMessage, liveTurn: true);
        }
      },
    );
  }

  void _scheduleLiveRestart() {
    if (!mounted || !liveConversation || _microphoneMuted || busy || _liveTurnSubmitted) {
      return;
    }

    _liveRestartTimer?.cancel();

    _liveRestartTimer = Timer(
      const Duration(milliseconds: 500),
      () async {
        if (!mounted || !liveConversation || _microphoneMuted || busy || _liveTurnSubmitted) {
          return;
        }

        // Invalidate callbacks from the previous recognition session
        // before stopping it, so stale results cannot alter the transcript.
        _liveListenGeneration++;

        await voice.stopListening();

        if (mounted &&
            liveConversation &&
            !busy &&
            !_microphoneMuted &&
            !_liveTurnSubmitted) {
          await listenForLiveTurn();
        }
      },
    );
  }

  Future<void> listenForLiveTurn() async {
    if (!mounted || !liveConversation || _microphoneMuted || busy || _liveTurnSubmitted) {
      return;
    }

    _liveRestartTimer?.cancel();
    final generation = ++_liveListenGeneration;

    setState(() {
      state = VoiceState.listening;
      transcript = _combinedLiveTranscript();
      soundLevel = 0;
      error = null;
    });

    try {
      final started = await voice.listen(
        onResult: (words, isFinal) {
          if (!mounted ||
              !liveConversation ||
              _microphoneMuted ||
              busy ||
              _liveTurnSubmitted ||
              generation != _liveListenGeneration) {
            return;
          }

          final cleanWords = words.trim();

          if (cleanWords.isNotEmpty) {
            _liveCurrent = cleanWords;
          }

          if (isFinal && cleanWords.isNotEmpty) {
            _liveCommitted = _mergeLiveText(
              _liveCommitted,
              cleanWords,
            );
            _liveCurrent = '';
          }

          if (cleanWords.isNotEmpty) {
            _scheduleLiveEndpoint();
          }

          final combined = _combinedLiveTranscript();

          setState(() {
            transcript = combined;
          });

          if (isFinal) {
            _scheduleLiveRestart();
          }
        },
        onSoundLevel: (level) {
          if (!mounted ||
              !liveConversation ||
              generation != _liveListenGeneration) {
            return;
          }

          final diagnosticNow = DateTime.now();
          if (_lastLiveSoundDiagnosticAt == null ||
              diagnosticNow.difference(_lastLiveSoundDiagnosticAt!) >=
                  const Duration(milliseconds: 500)) {
            _lastLiveSoundDiagnosticAt = diagnosticNow;
            debugPrint(
              'TIVA_LIVE_SOUND_DIAG level=${level.toStringAsFixed(2)}',
            );
          }

          final normalizedLevel =
              ((level + 2) / 12).clamp(0.0, 1.0).toDouble();

          setState(() {
            soundLevel = normalizedLevel;
          });
        },
      );

      if (!mounted || !liveConversation) {
        await voice.stopListening();
        return;
      }

      if (started) {
        _liveRecoveryAttempts = 0;
        return;
      }

      _liveRecoveryAttempts++;

      if (_liveRecoveryAttempts <= 4) {
        setState(() {
          error = 'Reconnecting speech recognition...';
        });
        _scheduleLiveRestart();
      } else {
        setState(() {
          error =
              'Speech recognition could not reconnect. Check microphone permission and Android speech services.';
          state = VoiceState.idle;
        });
      }
    } catch (e) {
      if (!mounted || !liveConversation) return;

      _liveRecoveryAttempts++;

      if (_liveRecoveryAttempts <= 4) {
        setState(() {
          error = 'Reconnecting speech recognition...';
        });
        _scheduleLiveRestart();
      } else {
        setState(() {
          error = 'Could not restart speech recognition: $e';
          state = VoiceState.idle;
        });
      }
    }
  }

  Future<void> toggleLiveMicrophone() async {
    if (!liveConversation || !liveVoice.isConnected) return;

    final mute = !_microphoneMuted;

    try {
      await liveVoice.setMuted(mute);

      if (!mounted) return;

      setState(() {
        _microphoneMuted = mute;
        soundLevel = 0;
        error = null;
        if (mute && state == VoiceState.listening) {
          state = VoiceState.idle;
        } else if (!mute) {
          state = VoiceState.listening;
        }
      });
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

    _liveSilenceTimer?.cancel();
    _liveRestartTimer?.cancel();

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
          state = VoiceState.idle;
          if (liveTurn) transcript = '';
        });
      }

      if (liveTurn && mounted && liveConversation) {
        _liveCommitted = '';
        _liveCurrent = '';
        _liveTurnSubmitted = false;
        _liveSilenceTimer?.cancel();

        await Future.delayed(const Duration(milliseconds: 300));

        if (mounted && liveConversation && !_microphoneMuted) {
          await listenForLiveTurn();
        }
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

    _liveSilenceTimer?.cancel();
    _liveRestartTimer?.cancel();
    _liveTurnSubmitted = true;
    _liveListenGeneration++;

    await voice.stopListening();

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
