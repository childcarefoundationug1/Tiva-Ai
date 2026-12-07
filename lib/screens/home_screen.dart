import 'package:flutter/material.dart';
import '../theme/tiva_theme.dart';

class HomeScreen extends StatelessWidget {
  final ValueChanged<String> onSendPrompt;
  final TextEditingController controller;
  final VoidCallback onAddAction;
  final VoidCallback onVoiceInput;
  final VoidCallback onVoiceMode;

  const HomeScreen({
    super.key,
    required this.onSendPrompt,
    required this.controller,
    required this.onAddAction,
    required this.onVoiceInput,
    required this.onVoiceMode,
  });

  static const List<Map<String, String>> suggestions = [
    {
      'title': 'Write code',
      'description': 'Create, explain or debug code',
      'prompt': 'Help me write and understand code.',
    },
    {
      'title': 'Learn something',
      'description': 'Explore a topic in detail',
      'prompt': 'Teach me an interesting topic step by step.',
    },
    {
      'title': 'Build something',
      'description': 'Turn an idea into a project',
      'prompt': 'Help me plan and build a project.',
    },
  ];

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        const Spacer(flex: 3),
        const Icon(
          Icons.auto_awesome_rounded,
          size: 43,
          color: TivaColors.mint,
        ),
        const SizedBox(height: 22),
        const Text(
          'What can I help with?',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 27,
            fontWeight: FontWeight.w700,
            letterSpacing: -.7,
          ),
        ),
        const SizedBox(height: 12),
        const Text(
          'Ask TIVA anything.',
          style: TextStyle(
            color: TivaColors.muted,
            fontSize: 15,
          ),
        ),
        const SizedBox(height: 27),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18),
          child: Column(
            children: suggestions.map((item) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 9),
                child: Material(
                  color: TivaColors.surface,
                  borderRadius: BorderRadius.circular(17),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(17),
                    onTap: () => onSendPrompt(item['prompt']!),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 13,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  item['title']!,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 14,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  item['description']!,
                                  style: const TextStyle(
                                    color: TivaColors.muted,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const Icon(
                            Icons.arrow_forward_rounded,
                            size: 18,
                            color: TivaColors.muted,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ),
        const Spacer(flex: 2),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 16),
          child: Container(
            padding: const EdgeInsets.fromLTRB(16, 5, 6, 5),
            decoration: BoxDecoration(
              color: TivaColors.surface,
              borderRadius: BorderRadius.circular(28),
              border: Border.all(
                color: Colors.white.withValues(alpha: .12),
              ),
            ),
            child: Row(
              children: [
                IconButton(
                    tooltip: 'More actions',
                    onPressed: onAddAction,
                    icon: const Icon(Icons.add_rounded),
                  ),
                  Expanded(
                  child: TextField(
                    controller: controller,
                    minLines: 1,
                    maxLines: 5,
                    textInputAction: TextInputAction.send,
                    onSubmitted: onSendPrompt,
                    decoration: const InputDecoration(
                      hintText: 'Message TIVA',
                      filled: false,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      contentPadding: EdgeInsets.symmetric(vertical: 12),
                    ),
                  ),
                ),
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: controller,
                  builder: (context, value, child) {
                    if (value.text.trim().isNotEmpty) {
                      return Material(
                        color: TivaColors.mint,
                        shape: const CircleBorder(),
                        child: IconButton(
                          tooltip: 'Send message',
                          onPressed: () => onSendPrompt(controller.text),
                          icon: const Icon(
                            Icons.arrow_upward_rounded,
                            color: Colors.black,
                          ),
                        ),
                      );
                    }
                    return Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: 'Voice input',
                          onPressed: onVoiceInput,
                          icon: const Icon(Icons.mic_none_rounded),
                        ),
                        IconButton(
                          tooltip: 'Voice mode',
                          onPressed: onVoiceMode,
                          icon: const Icon(Icons.graphic_eq_rounded),
                        ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
