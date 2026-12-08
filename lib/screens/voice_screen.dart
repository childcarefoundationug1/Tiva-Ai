import 'dart:async';
import 'package:flutter/material.dart';

import '../services/ai_service.dart';
import '../services/local_store.dart';
import '../services/voice_service.dart';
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

class _VoiceScreenState extends State<VoiceScreen> {
  final VoiceService voice = VoiceService();
  final AiService ai = AiService();
  final LocalStore store = LocalStore();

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
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) startLiveConversation();
    });
    voiceMessages.addAll(
      widget.initialMessages.map(
        (message) => Map<String, String>.from(message),
      ),
    );

    voice.onRecognitionError = (message) {
      if (!mounted || !liveConversation || busy) return;

      final partial = _liveCurrent.trim();
      if (partial.isNotEmpty) {
        _liveCommitted = [
          _liveCommitted,
          partial,
        ].where((part) => part.trim().isNotEmpty).join(' ');
        _liveCurrent = '';
      }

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

      _scheduleLiveRestart();
    };
  }

  @override
  void dispose() {
    _cancelLiveResponse();
    _liveSilenceTimer?.cancel();
    _liveRestartTimer?.cancel();
    _liveListenGeneration++;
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

  Future<void> startLiveConversation() async {
    if (!mounted || busy || liveConversation) return;

    _liveSilenceTimer?.cancel();
    _liveRestartTimer?.cancel();
    _liveCommitted = '';
    _liveCurrent = '';
    _liveRecoveryAttempts = 0;
    _liveTurnSubmitted = false;
    _liveResponseCancelled = false;

    setState(() {
      liveConversation = true;
      error = null;
      transcript = '';
      reply = '';
      draftController.clear();
      soundLevel = 0;
    });

    await listenForLiveTurn();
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
    await voice.stopListening();
    await voice.stopSpeaking();

    if (mounted) {
      setState(() => state = VoiceState.idle);
    }
  }

  String _combinedLiveTranscript() {
    return [_liveCommitted, _liveCurrent]
        .where((part) => part.trim().isNotEmpty)
        .join(' ')
        .trim();
  }

  void _scheduleLiveEndpoint() {
    _liveSilenceTimer?.cancel();
    if (_microphoneMuted || !liveConversation) return;

    // Submit only after 10 seconds without newly recognized speech.
    // Short pauses and recognition restarts must not discard the transcript.
    _liveSilenceTimer = Timer(
      const Duration(seconds: 10),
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
            _liveCommitted = [
              _liveCommitted,
              cleanWords,
            ].where((part) => part.trim().isNotEmpty).join(' ');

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
    if (!liveConversation) return;

    if (!_microphoneMuted) {
      _microphoneMuted = true;
      _liveListenGeneration++;
      _liveSilenceTimer?.cancel();
      _liveRestartTimer?.cancel();
      await voice.stopListening();

      if (mounted) {
        setState(() {
          soundLevel = 0;
          if (!busy) state = VoiceState.idle;
        });
      }
    } else {
      setState(() {
        _microphoneMuted = false;
        error = null;
      });

      if (!busy) {
        await listenForLiveTurn();
      }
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
        setState(() {
          error = e is AiServiceException
              ? e.message
              : "Could not complete TIVA's response: $e";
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
    final listening = state == VoiceState.listening;

    return Scaffold(
      backgroundColor: TivaColors.background,
      body: SafeArea(
        child: Column(
          children: [
            // Minimal Live conversation header.
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 16, 6),
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'End Live Voice',
                    onPressed: () async {
                      await endLiveConversation();
                      if (mounted) Navigator.of(context).pop();
                    },
                    icon: const Icon(Icons.keyboard_arrow_down_rounded),
                  ),
                  const Expanded(
                    child: Column(
                      children: [
                        Text(
                          'TIVA',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 1.5,
                          ),
                        ),
                        Text(
                          'LIVE CONVERSATION',
                          style: TextStyle(
                            color: TivaColors.cyan,
                            fontSize: 9,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 1.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 44),
                ],
              ),
            ),

            // Integrated conversation transcript.
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(18, 18, 18, 24),
                children: [
                  if (voiceMessages.isEmpty &&
                      transcript.isEmpty &&
                      reply.isEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 100),
                      child: Column(
                        children: [
                          Icon(
                            Icons.graphic_eq_rounded,
                            size: 42,
                            color: TivaColors.cyan,
                          ),
                          const SizedBox(height: 18),
                          Text(
                            _microphoneMuted
                                ? 'Microphone is muted'
                                : listening
                                    ? 'I’m listening'
                                    : 'What would you like to talk about?',
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: TivaColors.text,
                              fontSize: 17,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 8),
                          const Text(
                            'Speak naturally or type a message below.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: TivaColors.muted,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ),

                  for (final message in voiceMessages)
                    _conversationMessage(
                      message['role'] ?? '',
                      message['content'] ?? '',
                    ),

                  // Show the live transcript while speech is being captured.
                  if (!busy && transcript.trim().isNotEmpty)
                    _conversationMessage('user', transcript),

                  // Show the response as it streams from TIVA.
                  if (busy && reply.trim().isNotEmpty)
                    _conversationMessage('assistant', reply),

                  if (busy && reply.isEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 18, 4, 18),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 17,
                            height: 17,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: TivaColors.cyan,
                            ),
                          ),
                          const SizedBox(width: 12),
                          const Text(
                            'TIVA is thinking…',
                            style: TextStyle(
                              color: TivaColors.muted,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ),

                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 14),
                      child: Text(
                        error!,
                        style: const TextStyle(
                          color: TivaColors.pink,
                          fontSize: 12,
                        ),
                      ),
                    ),
                ],
              ),
            ),

            // Message composer and Live voice controls.
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    decoration: BoxDecoration(
                      color: TivaColors.surface,
                      borderRadius: BorderRadius.circular(28),
                      border: Border.all(
                        color: TivaColors.mint.withOpacity(0.25),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(
                          child: TextField(
                            controller: draftController,
                            minLines: 1,
                            maxLines: 5,
                            enabled: !busy,
                            textInputAction: TextInputAction.send,
                            onSubmitted: (_) => _sendLiveDraft(),
                            decoration: const InputDecoration(
                              hintText: 'Message TIVA…',
                              border: InputBorder.none,
                              contentPadding: EdgeInsets.fromLTRB(
                                18, 14, 8, 14,
                              ),
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.only(
                            right: 6,
                            bottom: 5,
                          ),
                          child: IconButton(
                            tooltip: 'Send message',
                            onPressed: busy ? null : _sendLiveDraft,
                            icon: const Icon(Icons.arrow_upward_rounded),
                            color: TivaColors.mint,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      _liveControl(
                        icon: _microphoneMuted
                            ? Icons.mic_off_rounded
                            : Icons.mic_rounded,
                        label: _microphoneMuted ? 'Unmute' : 'Mute',
                        background: TivaColors.surface,
                        onTap: toggleLiveMicrophone,
                      ),
                      const SizedBox(width: 46),
                      _liveControl(
                        icon: Icons.call_end_rounded,
                        label: 'End',
                        background: TivaColors.pink,
                        onTap: () async {
                          await endLiveConversation();
                          if (mounted) Navigator.of(context).pop();
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _microphoneMuted
                        ? 'MICROPHONE MUTED'
                        : status,
                    style: TextStyle(
                      color: _microphoneMuted
                          ? TivaColors.pink
                          : listening
                              ? TivaColors.mint
                              : TivaColors.muted,
                      fontSize: 9,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.5,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _conversationMessage(String role, String content) {
    final isUser = role == 'user';

    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.86,
        ),
        margin: const EdgeInsets.only(bottom: 18),
        padding: EdgeInsets.symmetric(
          horizontal: isUser ? 16 : 4,
          vertical: isUser ? 12 : 5,
        ),
        decoration: isUser
            ? BoxDecoration(
                color: TivaColors.surface,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(
                  color: TivaColors.cyan.withOpacity(0.18),
                ),
              )
            : null,
        child: Text(
          content,
          style: TextStyle(
            color: TivaColors.text,
            fontSize: 14,
            height: 1.55,
          ),
        ),
      ),
    );
  }

  Widget _liveControl({
    required IconData icon,
    required String label,
    required Color background,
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
              child: Icon(icon, color: Colors.white, size: 24),
            ),
          ),
        ),
        const SizedBox(height: 7),
        Text(
          label,
          style: const TextStyle(
            color: TivaColors.muted,
            fontSize: 11,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    );
  }
}
