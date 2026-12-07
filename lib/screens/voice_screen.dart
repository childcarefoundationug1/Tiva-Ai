import 'dart:math' as math;
import 'package:flutter/material.dart';

import '../services/ai_service.dart';
import '../services/local_store.dart';
import '../services/voice_service.dart';
import '../theme/tiva_theme.dart';
import '../widgets/glass_panel.dart';

enum VoiceState { idle, listening, thinking, speaking }

class VoiceScreen extends StatefulWidget {
  const VoiceScreen({super.key});

  @override
  State<VoiceScreen> createState() => _VoiceScreenState();
}

class _VoiceScreenState extends State<VoiceScreen>
    with SingleTickerProviderStateMixin {
  final VoiceService voice = VoiceService();
  final AiService ai = AiService();
  final LocalStore store = LocalStore();

  late final AnimationController animation;

  VoiceState state = VoiceState.idle;
  String transcript = '';
  String reply = '';
  String? error;
  double soundLevel = 0;
  bool autoSpeak = true;
  bool busy = false;
  bool liveConversation = false;
  bool _liveTurnSubmitted = false;
  final TextEditingController draftController = TextEditingController();
final List<Map<String, String>> voiceMessages = [];

  @override
  void initState() {
    super.initState();

    voice.onRecognitionError = (message) {
      if (!mounted || !liveConversation) return;

      setState(() {
        liveConversation = false;
        state = VoiceState.idle;
        soundLevel = 0;
        error = 'Speech recognition error: $message';
      });
    };

    animation = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    )..repeat();
  }

  @override
  void dispose() {
    animation.dispose();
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

  Future<void> endLiveConversation() async {
    if (!liveConversation) return;

    setState(() {
      liveConversation = false;
      soundLevel = 0;
      state = VoiceState.idle;
    });

    await voice.stopListening();
    await voice.stopSpeaking();

    if (mounted) {
      setState(() => state = VoiceState.idle);
    }
  }

  Future<void> listenForLiveTurn() async {
    if (!mounted || !liveConversation || busy) return;

    _liveTurnSubmitted = false;

    setState(() {
      state = VoiceState.listening;
      transcript = '';
      draftController.clear();
      soundLevel = 0;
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
          });

          if (isFinal &&
              words.trim().isNotEmpty &&
              liveConversation &&
              !busy &&
              !_liveTurnSubmitted) {
            _liveTurnSubmitted = true;

            Future.microtask(() async {
              await voice.stopListening();
              await processMessage(words, liveTurn: true);
            });
          } else if (isFinal && mounted && liveConversation &&
              !_liveTurnSubmitted) {
            Future.delayed(const Duration(milliseconds: 350), () async {
              if (mounted && liveConversation && !busy &&
                  !_liveTurnSubmitted) {
                await voice.stopListening();
                await listenForLiveTurn();
              }
            });
          }
        },
        onSoundLevel: (level) {
          if (!mounted) return;
          setState(() {
            soundLevel = ((level + 2) / 12).clamp(0.0, 1.0).toDouble();
          });
        },
      );

      if (!mounted) return;

      if (!liveConversation) {
        await voice.stopListening();
        return;
      }

      if (!started) {
        setState(() {
          liveConversation = false;
          state = VoiceState.idle;
          error = 'Microphone unavailable. Check microphone permission and Android speech services.';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          liveConversation = false;
          state = VoiceState.idle;
          error = 'Could not start live listening: $e';
        });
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

    setState(() {
      busy = true;
      state = VoiceState.thinking;
      transcript = message;
      reply = '';
      error = null;
      soundLevel = 0;
    });

    final responseBuffer = StringBuffer();
    final phraseBuffer = StringBuffer();
    Future<void> speechQueue = Future<void>.value();

    void queuePhrase(String phrase) {
      final clean = phrase.trim();
      if (clean.isEmpty) return;

      speechQueue = speechQueue.then((_) async {
        if (!mounted) return;
        if (liveTurn && !liveConversation) return;
        if (!liveTurn && !autoSpeak) return;

        setState(() => state = VoiceState.speaking);
        await voice.speak(clean);

        if (mounted && liveConversation) {
          setState(() => state = VoiceState.thinking);
        }
      });
    }

    try {
      final memories = await store.loadMemories();

      final messages = <Map<String, String>>[
        ...voiceMessages,
        {'role': 'user', 'content': message},
      ];

      await for (final fragment in ai.sendMessageStream(
        messages,
        memories: memories,
        mode: 'companion',
      )) {
        if (!mounted) return;

        responseBuffer.write(fragment);
        phraseBuffer.write(fragment);

        final current = phraseBuffer.toString();
        final parts = current.split(RegExp(r'(?<=[.!?])\s+'));

        if (parts.length > 1) {
          for (final phrase in parts.take(parts.length - 1)) {
            queuePhrase(phrase);
          }

          phraseBuffer
            ..clear()
            ..write(parts.last);
        }

        setState(() {
          reply = responseBuffer.toString();
        });
      }

      final response = responseBuffer.toString().trim();

      if (response.isEmpty) {
        throw AiServiceException(
          'TIVA received an empty response from the AI service.',
        );
      }

      voiceMessages
        ..add({'role': 'user', 'content': message})
        ..add({'role': 'assistant', 'content': response});

      if ((autoSpeak || liveTurn) && response.isNotEmpty) {
        queuePhrase(phraseBuffer.toString());
        await speechQueue;
      }

      if (mounted) {
        setState(() {
          reply = response;
          draftController.clear();
          transcript = '';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          error = e is AiServiceException
              ? e.message
              : "Could not complete TIVA's response: $e";
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          state = VoiceState.idle;
        });
      }

      if (liveTurn && mounted && liveConversation) {
        await Future.delayed(const Duration(milliseconds: 200));
        await listenForLiveTurn();
      }
    }
  }

  Future<void> stopSpeaking() async {
    await voice.stopSpeaking();
    if (mounted) setState(() => state = VoiceState.idle);
  }

  @override
  Widget build(BuildContext context) {
    final listening = state == VoiceState.listening;
    final speaking = state == VoiceState.speaking;
    final active = listening || speaking || state == VoiceState.thinking;

    return LayoutBuilder(
      builder: (context, constraints) {
        final globeSize = (constraints.maxWidth * .69).clamp(220.0, 300.0).toDouble();

        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
          child: Column(
            children: [
              const SizedBox(height: 8),
              const Text(
                'YOUR AI COMPANION',
                style: TextStyle(
                  color: TivaColors.cyan,
                  fontSize: 10,
                  letterSpacing: 3,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 9),
              const Text(
                'Talk to TIVA',
                style: TextStyle(
                  fontSize: 29,
                  fontWeight: FontWeight.w900,
                  letterSpacing: -.8,
                ),
              ),
              const SizedBox(height: 7),
              const Text(
                'A voice that listens. An intelligence that responds.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: TivaColors.muted,
                  fontSize: 12,
                ),
              ),
              SizedBox(height: constraints.maxHeight > 650 ? 25 : 12),

              AnimatedBuilder(
                animation: animation,
                builder: (context, child) {
                  final wave = (animation.value * 2 * 3.14159);
                  final pulse = (1 + (active ? .045 : .018) *
                      (1 + math.sin(wave * (listening ? 3 : 1.5))));

                  final vibration = listening
                      ? soundLevel * .035 * math.sin(wave * 12)
                      : speaking
                          ? .012 * math.sin(wave * 9)
                          : 0.0;

                  return Transform.translate(
                    offset: Offset(vibration * 100, 0),
                    child: Transform.scale(
                      scale: pulse,
                      child: SizedBox(
                        width: constraints.maxWidth - 40,
                        height: globeSize + 35,
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            Positioned.fill(
                              child: CustomPaint(
                                painter: _VoiceWavePainter(
                                  level: listening ? soundLevel : 0.0,
                                  phase: wave,
                                  orbRadius: globeSize / 2,
                                ),
                              ),
                            ),
                            for (int i = 0; i < 3; i++)
                              Transform.scale(
                                scale: 1 + i * .17 +
                                    (active ? .07 * animation.value : .015),
                                child: Container(
                                  width: globeSize * .68,
                                  height: globeSize * .68,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: TivaColors.cyan.withValues(
                                        alpha: active ? .16 - i * .035 : .07,
                                      ),
                                      width: 1.2,
                                    ),
                                  ),
                                ),
                              ),
                            Container(
                              width: globeSize,
                              height: globeSize,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                gradient: RadialGradient(
                                  center: const Alignment(-.35, -.4),
                                  radius: 1.05,
                                  colors: [
                                    const Color(0xFFBFFFF0).withValues(alpha: .75),
                                    TivaColors.cyan.withValues(alpha: .48),
                                    TivaColors.purple.withValues(alpha: .72),
                                    const Color(0xFF10251D),
                                    const Color(0xFF050B08),
                                  ],
                                  stops: const [0, .17, .43, .76, 1],
                                ),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: .65),
                                  width: 1.5,
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: TivaColors.cyan.withValues(
                                      alpha: active ? .55 : .24,
                                    ),
                                    blurRadius: active ? 55 : 34,
                                    spreadRadius: active ? 8 : 2,
                                  ),
                                  BoxShadow(
                                    color: TivaColors.purple.withValues(alpha: .4),
                                    blurRadius: 70,
                                    spreadRadius: 12,
                                  ),
                                ],
                              ),
                              child: ClipOval(
                                child: Stack(
                                  children: [
                                    Positioned(
                                      top: globeSize * .12,
                                      left: globeSize * .17,
                                      child: Container(
                                        width: globeSize * .28,
                                        height: globeSize * .11,
                                        decoration: BoxDecoration(
                                          borderRadius: BorderRadius.circular(100),
                                          gradient: LinearGradient(
                                            colors: [
                                              Colors.white.withValues(alpha: .65),
                                              Colors.white.withValues(alpha: .02),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                    Center(
                                      child: Icon(
                                        Icons.graphic_eq_rounded,
                                        size: globeSize * .25,
                                        color: Colors.white.withValues(alpha: .9),
                                      ),
                                    ),
                                    Positioned(
                                      bottom: globeSize * .12,
                                      left: globeSize * .2,
                                      right: globeSize * .2,
                                      child: Container(
                                        height: 2,
                                        decoration: BoxDecoration(
                                          borderRadius: BorderRadius.circular(20),
                                          gradient: const LinearGradient(
                                            colors: [
                                              Colors.transparent,
                                              Colors.white,
                                              TivaColors.cyan,
                                              Colors.transparent,
                                            ],
                                          ),
                                          boxShadow: [
                                            BoxShadow(
                                              color: TivaColors.cyan.withValues(alpha: .8),
                                              blurRadius: 12,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),

              const SizedBox(height: 13),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 250),
                child: Text(
                  status,
                  key: ValueKey(state),
                  style: TextStyle(
                    color: listening
                        ? TivaColors.pink
                        : speaking
                            ? TivaColors.cyan
                            : TivaColors.muted,
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 2.2,
                  ),
                ),
              ),
              const SizedBox(height: 19),

              GestureDetector(
                onTap: liveConversation
                    ? endLiveConversation
                    : busy
                        ? null
                        : startLiveConversation,
                child: Container(
                  width: 76,
                  height: 76,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: const LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [TivaColors.purple, Color(0xFF8FFFD0), TivaColors.cyan],
                    ),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: .5),
                      width: 1.2,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: TivaColors.purple.withValues(alpha: .4),
                        blurRadius: 25,
                        spreadRadius: 3,
                      ),
                    ],
                  ),
                  child: Icon(
                    liveConversation
                        ? Icons.stop_rounded
                        : Icons.mic_rounded,
                    size: 32,
                    color: Colors.white,
                  ),
                ),
              ),
              const SizedBox(height: 9),
              Text(
                liveConversation
                    ? 'TAP TO END CONVERSATION'
                    : 'TAP TO START LIVE CONVERSATION',
                style: const TextStyle(
                  color: TivaColors.muted,
                  fontSize: 9,
                  letterSpacing: 1.8,
                  fontWeight: FontWeight.w700,
                ),
              ),

              const SizedBox(height: 23),
              GlassPanel(
                padding: const EdgeInsets.all(17),
                radius: BorderRadius.circular(22),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'YOU SAID',
                      style: TextStyle(
                        color: TivaColors.cyan,
                        fontSize: 9,
                        letterSpacing: 2,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 9),
                    TextField(
                      controller: draftController,
                      enabled: !busy,
                      minLines: 2,
                      maxLines: 5,
                      onChanged: (value) {
                        setState(() => transcript = value);
                      },
                      style: const TextStyle(
                        color: TivaColors.text,
                        height: 1.5,
                        fontSize: 13,
                      ),
                      decoration: const InputDecoration(
                        hintText:
                            'Your words will appear here. Edit before sending.',
                        hintStyle: TextStyle(
                          color: TivaColors.muted,
                          fontSize: 12,
                        ),
                        border: InputBorder.none,
                        contentPadding: EdgeInsets.zero,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Align(
                      alignment: Alignment.centerRight,
                      child: ElevatedButton.icon(
                        onPressed: busy ||
                                draftController.text.trim().isEmpty
                            ? null
                            : () => processMessage(
                                  draftController.text.trim(),
                                ),
                        icon: const Icon(Icons.send_rounded, size: 17),
                        label: const Text('Send to TIVA'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: TivaColors.cyan,
                          foregroundColor: Colors.black,
                        ),
                      ),
                    ),
                    if (reply.isNotEmpty) ...[
                      const SizedBox(height: 16),
                      Divider(color: Colors.white.withValues(alpha: .12)),
                      const SizedBox(height: 9),
                      const Text(
                        'TIVA',
                        style: TextStyle(
                          color: TivaColors.purple,
                          fontSize: 9,
                          letterSpacing: 2,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        reply,
                        style: const TextStyle(height: 1.5, fontSize: 13),
                      ),
                    ],
                  ],
                ),
              ),

              if (error != null) ...[
                const SizedBox(height: 13),
                Text(
                  error!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: TivaColors.pink,
                    fontSize: 11,
                  ),
                ),
              ],

              const SizedBox(height: 15),
              GlassPanel(
                padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 5),
                radius: BorderRadius.circular(20),
                child: SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Spoken replies',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                  ),
                  subtitle: const Text(
                    'Let TIVA read its answers aloud',
                    style: TextStyle(fontSize: 10, color: TivaColors.muted),
                  ),
                  value: autoSpeak,
                  activeThumbColor: TivaColors.cyan,
                  onChanged: (value) => setState(() => autoSpeak = value),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}


class _VoiceWavePainter extends CustomPainter {
  final double level;
  final double phase;
  final double orbRadius;

  const _VoiceWavePainter({
    required this.level,
    required this.phase,
    required this.orbRadius,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final centerX = size.width / 2;
    final centerY = size.height / 2;
    final available = centerX - orbRadius - 5;

    if (available <= 2) return;

    final paint = Paint()
      ..color = TivaColors.mint.withValues(alpha: .95)
      ..strokeWidth = 2.2
      ..strokeCap = StrokeCap.round;

    for (int side in [-1, 1]) {
      for (int i = 0; i < 16; i++) {
        final progress = (i + 1) / 16;
        final x = centerX +
            side * (orbRadius + 5 + progress * available);

        final envelope = math.pow(1 - progress, .55).toDouble();
        final movement =
            .35 + .65 * ((math.sin(phase * 2 + i * .7) + 1) / 2);

        final height = 2.0 + level * 45 * envelope * movement;

        canvas.drawLine(
          Offset(x, centerY - height / 2),
          Offset(x, centerY + height / 2),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _VoiceWavePainter oldDelegate) {
    return oldDelegate.level != level ||
        oldDelegate.phase != phase ||
        oldDelegate.orbRadius != orbRadius;
  }
}
