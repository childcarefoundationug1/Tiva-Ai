import 'package:flutter/material.dart';
import '../theme/tiva_theme.dart';

class HomeScreen extends StatelessWidget {
  final ValueChanged<String> onSendPrompt;
  final TextEditingController controller;

  const HomeScreen({
    super.key,
    required this.onSendPrompt,
    required this.controller,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        const Spacer(),
        const Icon(
          Icons.auto_awesome_rounded,
          size: 62,
          color: TivaColors.mint,
        ),
        const SizedBox(height: 27),
        const Text(
          'Hello!',
          style: TextStyle(
            fontSize: 34,
            fontWeight: FontWeight.w800,
            letterSpacing: -.8,
          ),
        ),
        const SizedBox(height: 9),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 25),
          child: Text(
            'How may I assist you today?',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: TivaColors.muted,
              fontSize: 16,
            ),
          ),
        ),
        const Spacer(),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
          child: Container(
            padding: const EdgeInsets.fromLTRB(16, 5, 6, 5),
            decoration: BoxDecoration(
              color: TivaColors.surface,
              borderRadius: BorderRadius.circular(30),
              border: Border.all(
                color: Colors.white.withValues(alpha: .10),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: controller,
                    minLines: 1,
                    maxLines: 4,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (value) => onSendPrompt(value),
                    decoration: const InputDecoration(
                      hintText: 'Ask TIVA anything...',
                      filled: false,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      contentPadding: EdgeInsets.symmetric(vertical: 12),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Material(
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
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
