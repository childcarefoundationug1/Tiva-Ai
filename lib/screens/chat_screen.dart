import 'package:flutter/material.dart';
import '../theme/tiva_theme.dart';
import '../services/ai_service.dart';
import '../services/local_store.dart';
import '../services/voice_service.dart';

class _ChatMessage {
  final String role;
  final String content;
  const _ChatMessage(this.role, this.content);
}

class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key});
  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final controller = TextEditingController();
  final scrollController = ScrollController();
  final service = AiService();
  final store = LocalStore();
  final voice = VoiceService();
  final messages = <_ChatMessage>[];
  bool sending = false;
  bool listening = false;
  bool loadingHistory = true;
  bool voiceConversation = false;
  String mode = 'companion';
  String? error;

  @override
  void initState() {
    super.initState();
    _restoreHistory();
  }

  Future<void> _restoreHistory() async {
    final saved = await store.loadHistory();
    if (!mounted) return;
    setState(() {
      messages.addAll(saved.map((m) => _ChatMessage(m['role']!, m['content']!)));
      loadingHistory = false;
    });
    _scrollToBottom();
  }

  Future<void> _saveHistory() async {
    await store.saveHistory(messages.map((m) => {
      'role': m.role,
      'content': m.content,
    }).toList());
  }

  @override
  void dispose() {
    controller.dispose();
    scrollController.dispose();
    service.close();
    voice.dispose();
    super.dispose();
  }

  Future<bool> _confirmMemory(String text) async {
    final lower = text.toLowerCase().trim();
    const triggers = ['remember that ', 'remember this: ', 'save this: '];
    String? note;
    for (final trigger in triggers) {
      final at = lower.indexOf(trigger);
      if (at >= 0) {
        note = text.substring(at + trigger.length).trim();
        break;
      }
    }
    if (note == null || note.isEmpty || !mounted) return false;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Save this to TIVA memory?'),
        content: Text('TIVA can keep this note on your device:\n\n“$note”'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Not now')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Save note')),
        ],
      ),
    );
    if (accepted == true) {
      await store.addMemory(note);
      return true;
    }
    return false;
  }

  Future<void> send() async {
    final text = controller.text.trim();
    if (text.isEmpty || sending) return;
    controller.clear();

    // Memory is never saved silently: ask before storing an explicitly marked note.
    await _confirmMemory(text);
    if (!mounted) return;

    setState(() {
      messages.add(_ChatMessage('user', text));
      sending = true;
      error = null;
    });
    await _saveHistory();
    _scrollToBottom();

    try {
      final payload = messages.map((m) => {'role': m.role, 'content': m.content}).toList();
      final savedMemories = await store.loadMemories();
      final reply = await service.sendMessage(payload, memories: savedMemories, mode: mode);
      if (!mounted) return;
      setState(() {
        messages.add(_ChatMessage('assistant', reply));
        sending = false;
      });
      await _saveHistory();
      if (voiceConversation) {
        try { await voice.speak(reply); } catch (_) {
          if (mounted) setState(() => error = 'Reply received, but text-to-speech is unavailable.');
        }
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        sending = false;
        error = e is AiServiceException
            ? e.message
            : 'Could not reach TIVA. Check the backend address and connection.';
      });
    }
    _scrollToBottom();
  }

  Future<void> toggleListening() async {
    if (listening) {
      await voice.stopListening();
      if (mounted) setState(() => listening = false);
      return;
    }
    setState(() => error = null);
    final started = await voice.listen(onResult: (words, isFinal) {
      if (!mounted) return;
      setState(() {
        controller.text = words;
        controller.selection = TextSelection.collapsed(offset: controller.text.length);
        if (isFinal) listening = false;
      });
      if (isFinal && voiceConversation && words.trim().isNotEmpty) {
        send();
      }
    });
    if (!mounted) return;
    setState(() {
      listening = started;
      if (!started) error = 'Speech recognition is unavailable. Check microphone permission and Android speech services.';
    });
  }

  Future<void> speakLatest() async {
    for (final message in messages.reversed) {
      if (message.role == 'assistant') {
        try { await voice.speak(message.content); } catch (_) {
          if (mounted) setState(() => error = 'Text-to-speech is unavailable on this device.');
        }
        return;
      }
    }
  }

  Future<void> clearChat() async {
    setState(() { messages.clear(); error = null; });
    await store.clearHistory();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (scrollController.hasClients) {
        scrollController.animateTo(scrollController.position.maxScrollExtent,
            duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
      }
    });
  }

  String get modeLabel => switch (mode) {
    'jokes' => 'Jokes & Fun',
    'coding' => 'Coding',
    'research' => 'Research',
    _ => 'Companion',
  };

  @override
  Widget build(BuildContext context) => Column(children: [
    Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 2),
      child: Row(children: [
        const Icon(Icons.tune_rounded, size: 17, color: TivaColors.muted),
        const SizedBox(width: 7),
        DropdownButton<String>(
          value: mode,
          underline: const SizedBox.shrink(),
          dropdownColor: TivaColors.surface,
          style: const TextStyle(color: TivaColors.text, fontSize: 12),
          items: const [
            DropdownMenuItem(value: 'companion', child: Text('Companion')),
            DropdownMenuItem(value: 'jokes', child: Text('Jokes & Fun')),
            DropdownMenuItem(value: 'coding', child: Text('Coding')),
            DropdownMenuItem(value: 'research', child: Text('Research')),
          ],
          onChanged: sending ? null : (value) => setState(() => mode = value ?? 'companion'),
        ),
        const Spacer(),
        IconButton(
          tooltip: voiceConversation ? 'Turn voice conversation off' : 'Turn voice conversation on',
          onPressed: () => setState(() => voiceConversation = !voiceConversation),
          icon: Icon(voiceConversation ? Icons.record_voice_over_rounded : Icons.voice_over_off_rounded,
              color: voiceConversation ? TivaColors.cyan : TivaColors.muted),
        ),
        if (messages.isNotEmpty)
          PopupMenuButton<String>(
            onSelected: (value) {
              if (value == 'clear') clearChat();
              if (value == 'speak') speakLatest();
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'speak', child: Text('Speak latest reply')),
              PopupMenuItem(value: 'clear', child: Text('Clear chat history')),
            ],
            icon: const Icon(Icons.more_horiz, color: TivaColors.muted),
          ),
      ]),
    ),
    Expanded(
      child: loadingHistory
          ? const Center(child: CircularProgressIndicator())
          : messages.isEmpty
              ? _emptyState()
              : ListView.builder(
                  controller: scrollController,
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                  itemCount: messages.length + (sending ? 1 : 0),
                  itemBuilder: (context, index) {
                    if (index == messages.length) return const _Bubble(isUser: false, text: 'Tiva is thinking…');
                    final message = messages[index];
                    return _Bubble(isUser: message.role == 'user', text: message.content);
                  },
                ),
    ),
    if (error != null)
      Container(
        width: double.infinity, margin: const EdgeInsets.fromLTRB(14, 0, 14, 8),
        padding: const EdgeInsets.all(11),
        decoration: BoxDecoration(color: const Color(0xFF3A202B), borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.redAccent.withOpacity(.3))),
        child: Text(error!, style: const TextStyle(fontSize: 11, height: 1.4)),
      ),
    Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 14),
      child: Row(children: [
        IconButton(
          tooltip: listening ? 'Stop listening' : 'Voice input',
          onPressed: sending ? null : toggleListening,
          icon: Icon(listening ? Icons.mic : Icons.mic_none_rounded,
              color: listening ? TivaColors.pink : TivaColors.cyan),
        ),
        Expanded(child: TextField(
          controller: controller, minLines: 1, maxLines: 4,
          textInputAction: TextInputAction.send, onSubmitted: (_) => send(),
          decoration: InputDecoration(
            hintText: listening ? 'Listening…' : (voiceConversation ? 'Speak to Tiva…' : 'Message Tiva…'),
            contentPadding: const EdgeInsets.symmetric(horizontal: 15, vertical: 14),
          ),
        )),
        const SizedBox(width: 7),
        IconButton.filled(
          onPressed: sending ? null : send,
          icon: const Icon(Icons.arrow_upward_rounded),
          style: IconButton.styleFrom(backgroundColor: TivaColors.purple, foregroundColor: Colors.white, padding: const EdgeInsets.all(14)),
        ),
      ]),
    ),
  ]);

  Widget _emptyState() => Center(
    child: Padding(
      padding: const EdgeInsets.all(28),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 76, height: 76,
          decoration: BoxDecoration(shape: BoxShape.circle, color: TivaColors.purple.withOpacity(.16),
              border: Border.all(color: TivaColors.purple.withOpacity(.5))),
          child: const Icon(Icons.auto_awesome, size: 36, color: TivaColors.cyan)),
        const SizedBox(height: 18),
        const Text('Let’s talk.', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 23)),
        const SizedBox(height: 8),
        const Text('Choose a mode, type or dictate a message, and Tiva will respond through your connected AI backend.',
            textAlign: TextAlign.center, style: TextStyle(color: TivaColors.muted, height: 1.5)),
      ]),
    ),
  );
}

class _Bubble extends StatelessWidget {
  final bool isUser;
  final String text;
  const _Bubble({required this.isUser, required this.text});

  @override
  Widget build(BuildContext context) => Align(
    alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
    child: Container(
      constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .82),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 12),
      decoration: BoxDecoration(
        color: isUser ? TivaColors.purple.withOpacity(.30) : TivaColors.surface,
        borderRadius: BorderRadius.only(
          topLeft: const Radius.circular(18), topRight: const Radius.circular(18),
          bottomLeft: Radius.circular(isUser ? 18 : 5), bottomRight: Radius.circular(isUser ? 5 : 18)),
        border: Border.all(color: isUser ? TivaColors.purple.withOpacity(.35) : Colors.white10)),
      child: Text(text, style: const TextStyle(fontSize: 14, height: 1.45)),
    ),
  );
}
