import 'package:flutter/material.dart';
import '../theme/tiva_theme.dart';
import '../services/ai_service.dart';
import '../services/local_store.dart';
import '../services/voice_service.dart';
import '../widgets/glass_panel.dart';

class _ChatMessage {
  final String role;
  final String content;
  const _ChatMessage(this.role, this.content);
}

class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key});
  @override
  ChatScreenState createState() => ChatScreenState();
}

class ChatScreenState extends State<ChatScreen> {
  final controller = TextEditingController();
  final scrollController = ScrollController();
  final service = AiService();
  final store = LocalStore();
  final voice = VoiceService();
  final messages = <_ChatMessage>[];
  List<Map<String, dynamic>> conversations = [];
  bool sending = false;
  bool listening = false;

  bool _dictationActive = false;
  int _dictationGeneration = 0;
  int _dictationSegment = 0;
  String _dictationBaseText = '';
  String _dictationCommitted = '';
  String _dictationCurrent = '';
  bool loadingHistory = true;
  bool voiceConversation = false;
  String mode = 'companion';
  String? error;
  late String conversationId;
  String conversationTitle = 'New conversation';

  @override
  void initState() {
    super.initState();
    conversationId = _newId();
    _restoreConversations();
  }

  String _newId() => DateTime.now().microsecondsSinceEpoch.toString();

  Future<void> _restoreConversations() async {
    final saved = await store.loadConversations();
    if (!mounted) return;
    setState(() {
      conversations = saved;
      if (saved.isNotEmpty) _applyConversation(saved.first);
      loadingHistory = false;
    });
    _scrollToBottom();
  }

  void _applyConversation(Map<String, dynamic> item) {
    conversationId = item['id'] as String;
    conversationTitle = item['title'] as String? ?? 'New conversation';
    messages
      ..clear()
      ..addAll((item['messages'] as List? ?? const []).whereType<Map>().map((m) =>
          _ChatMessage(m['role']?.toString() ?? '', m['content']?.toString() ?? '')));
  }

  Future<void> _refreshConversations() async {
    conversations = await store.loadConversations();
    if (mounted) setState(() {});
  }

  Future<void> _saveCurrent() async {
    final payload = messages.map((m) => {'role': m.role, 'content': m.content}).toList();
    if (payload.isEmpty) return;
    await store.saveConversation(conversationId, conversationTitle, payload);
    await _refreshConversations();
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
      if (at >= 0) { note = text.substring(at + trigger.length).trim(); break; }
    }
    if (note == null || note.isEmpty || !mounted) return false;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: TivaColors.surface,
        title: const Text('Save this to TIVA memory?'),
        content: Text('TIVA can keep this note on your device:\n\n“$note”'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Not now')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Save note')),
        ],
      ),
    );
    if (accepted == true) { await store.addMemory(note); return true; }
    return false;
  }

  Future<void> submitPrompt(String text) async {
    if (!mounted || text.trim().isEmpty || sending) return;
    controller.text = text.trim();
    await send();
  }

  Future<void> send() async {
    final text = controller.text.trim();
    if (text.isEmpty || sending) return;
    controller.clear();
    await _confirmMemory(text);
    if (!mounted) return;

    setState(() {
      if (messages.isEmpty && conversationTitle == 'New conversation') {
        final clean = text.replaceAll(RegExp(r'\s+'), ' ').trim();
        conversationTitle = clean.length > 30 ? '${clean.substring(0, 30)}…' : clean;
      }
      messages.add(_ChatMessage('user', text));
      sending = true;
      error = null;
    });
    await _saveCurrent();
    _scrollToBottom();

    try {
      final payload = messages.map((m) => {'role': m.role, 'content': m.content}).toList();
      final savedMemories = await store.loadMemories();
      final reply = await service.sendMessage(payload, memories: savedMemories, mode: mode);
      if (!mounted) return;
      setState(() { messages.add(_ChatMessage('assistant', reply)); sending = false; });
      await _saveCurrent();
      if (voiceConversation) {
        try { await voice.speak(reply); } catch (_) {
          if (mounted) setState(() => error = 'Reply received, but text-to-speech is unavailable.');
        }
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        sending = false;
        error = e is AiServiceException ? e.message : 'Could not reach TIVA. Check the backend address and connection.';
      });
      await _saveCurrent();
    }
    _scrollToBottom();
  }

  Future<void> startNewChat() async => _newConversation();

  Future<void> _newConversation() async {
    if (sending) return;
    setState(() {
      conversationId = _newId();
      conversationTitle = 'New conversation';
      messages.clear();
      error = null;
    });
    _scrollToBottom();
  }

  Future<void> _openConversation(Map<String, dynamic> item) async {
    if (sending) return;
    setState(() { _applyConversation(item); error = null; });
    _scrollToBottom();
  }

  Future<void> _showHistory() async {
    await _refreshConversations();
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => _ConversationSheet(
        conversations: conversations,
        activeId: conversationId,
        onOpen: (item) async {
          Navigator.pop(sheetContext);
          await _openConversation(item);
        },
        onRename: (item) async {
          final value = await _askRename(sheetContext, item['title'] as String? ?? 'New conversation');
          if (value != null && value.trim().isNotEmpty) {
            await store.renameConversation(item['id'] as String, value.trim());
            await _refreshConversations();
            if (sheetContext.mounted) Navigator.pop(sheetContext);
          }
        },
        onDelete: (item) async {
          final yes = await showDialog<bool>(
            context: sheetContext,
            builder: (dialogContext) => AlertDialog(
              backgroundColor: TivaColors.surface,
              title: const Text('Delete conversation?'),
              content: Text('“${item['title']}” will be removed from this device.'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
                FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Delete')),
              ],
            ),
          );
          if (yes == true) {
            final id = item['id'] as String;
            await store.deleteConversation(id);
            if (id == conversationId) await _newConversation();
            await _refreshConversations();
            if (sheetContext.mounted) Navigator.pop(sheetContext);
          }
        },
      ),
    );
  }

  Future<String?> _askRename(BuildContext context, String current) async {
    final edit = TextEditingController(text: current);
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: TivaColors.surface,
        title: const Text('Rename conversation'),
        content: TextField(controller: edit, autofocus: true, maxLength: 50,
          decoration: const InputDecoration(hintText: 'Conversation name')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, edit.text), child: const Text('Save')),
        ],
      ),
    );
    edit.dispose();
    return result;
  }

  Future<void> toggleListening() async {
    if (_dictationActive) {
      _dictationActive = false;
      _dictationGeneration++;
      await voice.stopListening();

      if (mounted) {
        setState(() => listening = false);
      }
      return;
    }

    if (sending) return;

    _dictationActive = true;
    final generation = ++_dictationGeneration;

    _dictationBaseText = controller.text.trim();
    _dictationCommitted = '';
    _dictationCurrent = '';

    if (mounted) {
      setState(() {
        listening = true;
        error = null;
      });
    }

    await _listenDictationSegment(generation);
  }

  Future<void> _listenDictationSegment(int generation) async {
    if (!_dictationActive ||
        generation != _dictationGeneration ||
        !mounted) {
      return;
    }

    final segment = ++_dictationSegment;
    _dictationCurrent = '';

    final started = await voice.listen(
      onResult: (words, isFinal) {
        if (!mounted ||
            !_dictationActive ||
            generation != _dictationGeneration) {
          return;
        }

        _dictationCurrent = words.trim();

        if (isFinal && _dictationCurrent.isNotEmpty) {
          _dictationCommitted = [
            _dictationCommitted,
            _dictationCurrent,
          ].where((part) => part.isNotEmpty).join(' ');

          _dictationCurrent = '';
        }

        final combined = [
          _dictationBaseText,
          _dictationCommitted,
          _dictationCurrent,
        ].where((part) => part.isNotEmpty).join(' ');

        setState(() {
          controller.value = TextEditingValue(
            text: combined,
            selection: TextSelection.collapsed(offset: combined.length),
          );
        });

        if (isFinal) {
          Future.delayed(const Duration(milliseconds: 250), () {
            if (_dictationActive &&
                generation == _dictationGeneration &&
                mounted) {
              _listenDictationSegment(generation);
            }
          });
        }
      },
    );

    if (!started &&
        segment == _dictationSegment &&
        _dictationActive &&
        generation == _dictationGeneration &&
        mounted) {
      _dictationActive = false;
      setState(() {
        listening = false;
        error = 'Speech recognition stopped or is unavailable. Check microphone permission and Android speech services.';
      });
    }
  }

  Future<void> speakLatest() async {
    for (final message in messages.reversed) {
      if (message.role == 'assistant') {
        try { await voice.speak(message.content); }
        catch (_) { if (mounted) setState(() => error = 'Text-to-speech is unavailable on this device.'); }
        return;
      }
    }
  }

  Future<void> clearCurrentConversation() async {
    final yes = await showDialog<bool>(context: context, builder: (dialogContext) => AlertDialog(
      backgroundColor: TivaColors.surface,
      title: const Text('Clear this conversation?'),
      content: const Text('This conversation will be deleted from this device.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Delete')),
      ],
    ));
    if (yes == true) {
      await store.deleteConversation(conversationId);
      await _newConversation();
      await _refreshConversations();
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (scrollController.hasClients) {
        scrollController.animateTo(scrollController.position.maxScrollExtent,
            duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
      }
    });
  }

  @override
  Widget build(BuildContext context) => Column(children: [
    Padding(
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
      child: Row(children: [
        GlassPanel(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2), radius: BorderRadius.circular(18), blur: 12,
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.tune_rounded, size: 16, color: TivaColors.cyan),
            const SizedBox(width: 5),
            DropdownButton<String>(value: mode, underline: const SizedBox.shrink(), dropdownColor: TivaColors.surface,
              style: const TextStyle(color: TivaColors.text, fontSize: 12),
              items: const [
                DropdownMenuItem(value: 'companion', child: Text('Companion')),
                DropdownMenuItem(value: 'jokes', child: Text('Jokes & Fun')),
                DropdownMenuItem(value: 'coding', child: Text('Coding')),
                DropdownMenuItem(value: 'research', child: Text('Research')),
              ], onChanged: sending ? null : (v) => setState(() => mode = v ?? 'companion')),
          ])),
        const Spacer(),
        GlassIconButton(icon: Icons.add_rounded, tooltip: 'New conversation', onTap: _newConversation),
        const SizedBox(width: 7),
        GlassIconButton(icon: Icons.history_rounded, tooltip: 'Conversation history', onTap: _showHistory),
        const SizedBox(width: 7),
        GlassIconButton(icon: voiceConversation ? Icons.record_voice_over_rounded : Icons.voice_over_off_rounded,
          tooltip: 'Toggle voice conversation', onTap: () => setState(() => voiceConversation = !voiceConversation)),
        if (messages.isNotEmpty) PopupMenuButton<String>(
          onSelected: (value) { if (value == 'speak') speakLatest(); if (value == 'delete') clearCurrentConversation(); },
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'speak', child: Text('Speak latest reply')),
            PopupMenuItem(value: 'delete', child: Text('Delete this conversation')),
          ], icon: const Icon(Icons.more_horiz, color: TivaColors.muted)),
      ]),
    ),
    Expanded(child: loadingHistory
      ? const Center(child: CircularProgressIndicator(color: TivaColors.cyan))
      : messages.isEmpty ? _emptyState() : ListView.builder(
          controller: scrollController,
          padding: const EdgeInsets.fromLTRB(15, 10, 15, 16),
          itemCount: messages.length + (sending ? 1 : 0),
          itemBuilder: (context, index) {
            if (index == messages.length) return const _Bubble(isUser: false, text: 'Tiva is thinking…');
            final message = messages[index];
            return _Bubble(isUser: message.role == 'user', text: message.content);
          },
        )),
    if (error != null) Container(width: double.infinity, margin: const EdgeInsets.fromLTRB(14, 0, 14, 8),
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(color: const Color(0xAA3A202B), borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.redAccent.withValues(alpha: .3))),
      child: Text(error!, style: const TextStyle(fontSize: 11, height: 1.4))),
    Padding(padding: const EdgeInsets.fromLTRB(12, 7, 12, 13), child: GlassPanel(
      padding: const EdgeInsets.fromLTRB(8, 7, 8, 7), radius: BorderRadius.circular(28), blur: 20, glow: true,
      child: Row(children: [
        IconButton(tooltip: listening ? 'Stop listening' : 'Voice input', onPressed: sending ? null : toggleListening,
          icon: Icon(listening ? Icons.mic : Icons.mic_none_rounded, color: listening ? TivaColors.pink : TivaColors.cyan)),
        Expanded(child: TextField(controller: controller, minLines: 1, maxLines: 4,
          textInputAction: TextInputAction.send, onSubmitted: (_) => send(),
          decoration: InputDecoration(hintText: listening ? 'Listening…' : 'Message Tiva…', filled: false,
            border: InputBorder.none, enabledBorder: InputBorder.none, focusedBorder: InputBorder.none,
            contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10)))),
        const SizedBox(width: 4),
        Container(decoration: const BoxDecoration(shape: BoxShape.circle, color: TivaColors.mint),
          child: IconButton(onPressed: sending ? null : send, icon: const Icon(Icons.arrow_upward_rounded, color: Colors.white))),
      ]),
    )),
  ]);

  Widget _emptyState() => Center(child: Padding(padding: const EdgeInsets.all(28), child: Column(
    mainAxisSize: MainAxisSize.min, children: [
      GlassPanel(padding: const EdgeInsets.all(20), radius: BorderRadius.circular(34), glow: true,
        child: const Icon(Icons.auto_awesome_rounded, size: 40, color: TivaColors.cyan)),
      const SizedBox(height: 20),
      const Text('Let’s talk.', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 25)),
      const SizedBox(height: 8),
      const Text('Start a fresh conversation or open one from your history. Your chats are saved on this device.',
        textAlign: TextAlign.center, style: TextStyle(color: TivaColors.muted, height: 1.5)),
      const SizedBox(height: 18),
      OutlinedButton.icon(onPressed: _newConversation, icon: const Icon(Icons.add), label: const Text('New conversation')),
    ],
  )));
}

class _Bubble extends StatelessWidget {
  final bool isUser;
  final String text;
  const _Bubble({required this.isUser, required this.text});
  @override
  Widget build(BuildContext context) => Align(
    alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
    child: Container(constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .84),
      margin: const EdgeInsets.only(bottom: 12),
      child: GlassPanel(
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 12),
        radius: BorderRadius.only(topLeft: const Radius.circular(19), topRight: const Radius.circular(19),
          bottomLeft: Radius.circular(isUser ? 19 : 5), bottomRight: Radius.circular(isUser ? 5 : 19)),
        tint: isUser ? const Color(0xFF193A30) : TivaColors.surface2, blur: 0,
        child: Text(text, style: const TextStyle(fontSize: 14, height: 1.48)),
      ),
    ),
  );
}

class _ConversationSheet extends StatefulWidget {
  final List<Map<String, dynamic>> conversations;
  final String activeId;
  final ValueChanged<Map<String, dynamic>> onOpen;
  final ValueChanged<Map<String, dynamic>> onRename;
  final ValueChanged<Map<String, dynamic>> onDelete;
  const _ConversationSheet({required this.conversations, required this.activeId,
    required this.onOpen, required this.onRename, required this.onDelete});
  @override
  State<_ConversationSheet> createState() => _ConversationSheetState();
}

class _ConversationSheetState extends State<_ConversationSheet> {
  final search = TextEditingController();
  @override
  void dispose() { search.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) {
    final filtered = widget.conversations.where((c) => (c['title'] as String).toLowerCase().contains(search.text.toLowerCase())).toList();
    return SafeArea(child: Padding(padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: GlassPanel(
        padding: const EdgeInsets.fromLTRB(18, 18, 18, 20),
        radius: const BorderRadius.vertical(top: Radius.circular(28)), blur: 24, tint: const Color(0xFF17285C), glow: true,
        child: SizedBox(height: MediaQuery.sizeOf(context).height * .72, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [const Expanded(child: Text('Conversation history', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800))),
            Text('${widget.conversations.length}', style: const TextStyle(color: TivaColors.cyan, fontWeight: FontWeight.w700))]),
          const SizedBox(height: 13),
          TextField(controller: search, onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search conversations', contentPadding: EdgeInsets.symmetric(vertical: 12))),
          const SizedBox(height: 12),
          Expanded(child: filtered.isEmpty
            ? const Center(child: Text('No conversations found.', style: TextStyle(color: TivaColors.muted)))
            : ListView.separated(itemCount: filtered.length, separatorBuilder: (_, __) => const SizedBox(height: 7),
              itemBuilder: (context, index) {
                final item = filtered[index];
                final active = item['id'] == widget.activeId;
                final count = (item['messages'] as List? ?? const []).length;
                return Material(color: Colors.transparent, child: InkWell(borderRadius: BorderRadius.circular(17),
                  onTap: () => widget.onOpen(item), child: Container(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(color: active ? TivaColors.purple.withValues(alpha: .23) : Colors.white.withValues(alpha: .055),
                      borderRadius: BorderRadius.circular(17), border: Border.all(color: active ? TivaColors.cyan.withValues(alpha: .45) : Colors.white.withValues(alpha: .10))),
                    child: Row(children: [
                      const Icon(Icons.forum_outlined, color: TivaColors.cyan, size: 20), const SizedBox(width: 11),
                      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(item['title'] as String, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
                        const SizedBox(height: 3), Text('$count messages', style: const TextStyle(fontSize: 10, color: TivaColors.muted)),
                      ])),
                      PopupMenuButton<String>(onSelected: (v) { if (v == 'rename') widget.onRename(item); if (v == 'delete') widget.onDelete(item); },
                        itemBuilder: (_) => const [PopupMenuItem(value: 'rename', child: Text('Rename')), PopupMenuItem(value: 'delete', child: Text('Delete'))],
                        icon: const Icon(Icons.more_vert, color: TivaColors.muted, size: 19)),
                    ]),
                  )),
                );
              })),
        ])),
      ),
    ));
  }
}
