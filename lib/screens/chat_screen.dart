import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import '../theme/tiva_theme.dart';
import '../services/ai_service.dart';
import '../services/tiva_notification_service.dart';
import '../services/local_store.dart';
import '../services/voice_service.dart';
import '../services/tiva_transcript_normalizer.dart';
import '../services/tiva_speech_normalizer.dart';
import 'voice_screen.dart';
import '../widgets/glass_panel.dart';

class _ChatMessage {
  final String role;
  final String content;
  final List<Map<String, String>> attachments;
  final DateTime? sentAt;

  const _ChatMessage(
    this.role,
    this.content, {
    this.attachments = const [],
    this.sentAt,
  });
}

class _PickedAttachment {
  final PlatformFile file;
  final Uint8List? previewBytes;

  const _PickedAttachment({
    required this.file,
    this.previewBytes,
  });
}

class ChatScreen extends StatefulWidget {
  final VoidCallback? onAddAction;

  const ChatScreen({
    super.key,
    this.onAddAction,
  });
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
  final List<_PickedAttachment> _pendingAttachments = [];
  List<Map<String, dynamic>> conversations = [];
  bool sending = false;
  bool listening = false;

  bool _dictationActive = false;
  int _dictationGeneration = 0;
  int _dictationSegment = 0;
  bool _dictationRestartScheduled = false;
  int _dictationStartFailures = 0;
  int _dictationListeningChecks = 0;
  String _dictationBaseText = '';
  String _dictationCommitted = '';
  String _dictationCurrent = '';
  bool loadingHistory = true;
  bool voiceConversation = false;
  String mode = 'companion';
  String? error;
  late String conversationId;
  String conversationTitle = 'New conversation';
  int? _editingMessageIndex;
  int? _selectedMessageIndex;
  int? _speakingMessageIndex;
  int _responseSpeechGeneration = 0;

  @override
  void initState() {
    super.initState();
    conversationId = _newId();
    voice.onRecognitionStatus = (status) {
      if (status.toLowerCase() == 'done' && _dictationActive) {
        _scheduleDictationRestart(_dictationGeneration);
      }
    };
    voice.onRecognitionError = (_) {
      if (_dictationActive) {
        _scheduleDictationRestart(_dictationGeneration);
      }
    };
    _restoreConversations();
  }

  String _newId() => DateTime.now().microsecondsSinceEpoch.toString();

  // Merge Android recognition results without repeating words that
  // were already committed by an earlier partial or final result.
  String _mergeDictationText(String existing, String incoming) {
    final oldText = existing.trim().replaceAll(RegExp(r'\s+'), ' ');
    final newText = incoming.trim().replaceAll(RegExp(r'\s+'), ' ');

    if (oldText.isEmpty) return newText;
    if (newText.isEmpty) return oldText;

    final oldLower = oldText.toLowerCase();
    final newLower = newText.toLowerCase();

    if (oldLower == newLower ||
        oldLower.endsWith(' $newLower')) {
      return oldText;
    }

    // Some recognizers return the entire accumulated sentence again.
    if (newLower.startsWith('$oldLower ')) {
      return newText;
    }

    final oldWords = oldText.split(' ');
    final newWords = newText.split(' ');
    var overlap = 0;
    final maximum = oldWords.length < newWords.length
        ? oldWords.length
        : newWords.length;

    for (var count = 1; count <= maximum; count++) {
      final oldTail = oldWords.skip(oldWords.length - count).join(' ');
      final newHead = newWords.take(count).join(' ');

      if (oldTail.toLowerCase() == newHead.toLowerCase()) {
        overlap = count;
      }
    }

    return [
      oldText,
      ...newWords.skip(overlap),
    ].join(' ');
  }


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
    _editingMessageIndex = null;
    _selectedMessageIndex = null;
    controller.clear();
    conversationId = item['id'] as String;
    conversationTitle = item['title'] as String? ?? 'New conversation';
    _pendingAttachments.clear();
    messages
      ..clear()
      ..addAll(
        (item['messages'] as List? ?? const [])
            .whereType<Map>()
            .map((m) {
          final savedAttachments =
              (m['attachments'] as List? ?? const [])
                  .whereType<Map>()
                  .map((a) => <String, String>{
                        'name': a['name']?.toString() ?? '',
                        'extension': a['extension']?.toString() ?? '',
                      })
                  .where((a) => a['name']!.isNotEmpty)
                  .toList();

          return _ChatMessage(
            m['role']?.toString() ?? '',
            m['content']?.toString() ?? '',
            attachments: savedAttachments,
            sentAt: DateTime.tryParse(m['sentAt']?.toString() ?? ''),
          );
        }),
      );
  }

  Future<void> _refreshConversations() async {
    conversations = await store.loadConversations();
    if (mounted) setState(() {});
  }

  Future<void> _saveCurrent() async {
    final payload = messages.map((m) => <String, dynamic>{
      'role': m.role,
      'content': m.content,
      if (m.sentAt != null) 'sentAt': m.sentAt!.toIso8601String(),
      if (m.attachments.isNotEmpty) 'attachments': m.attachments,
    }).toList();
    if (payload.isEmpty) return;
    await store.saveConversation(conversationId, conversationTitle, payload);
    await _refreshConversations();
  }

  @override
  void dispose() {
    _dictationActive = false;
    _dictationGeneration++;
    voice.onRecognitionStatus = null;
    voice.onRecognitionError = null;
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

  Future<void> _beginEditMessage(int index) async {
    if (sending || index < 0 || index >= messages.length) return;

    if (_dictationActive || listening) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Stop voice dictation before editing a message.'),
        ),
      );
      return;
    }

    if (_pendingAttachments.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Send or remove your selected attachments before editing.',
          ),
        ),
      );
      return;
    }

    final message = messages[index];
    if (message.role != 'user') return;

    if (message.attachments.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Messages with attachments cannot be edited. Send a new message instead.',
          ),
        ),
      );
      return;
    }

    if (controller.text.trim().isNotEmpty) {
      final discard = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Replace current draft?'),
          content: const Text(
            'Entering edit mode will replace the text currently in the composer.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Keep draft'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Continue'),
            ),
          ],
        ),
      );

      if (discard != true || !mounted) return;
    }

    if (!mounted ||
        sending ||
        index >= messages.length ||
        messages[index].role != 'user' ||
        messages[index].content != message.content) {
      return;
    }

    await _stopResponseSpeech();
    if (!mounted) return;

    setState(() {
      _editingMessageIndex = index;
      _selectedMessageIndex = null;
      controller.text = message.content;
      controller.selection = TextSelection.collapsed(
        offset: controller.text.length,
      );
    });
  }

  void _cancelEditMessage() {
    if (_editingMessageIndex == null) return;

    setState(() {
      _editingMessageIndex = null;
      controller.clear();
    });
  }

  Future<void> send() async {
    if (sending) return;

    await _stopResponseSpeech();
    if (!mounted) return;

    // Stop normal-chat dictation before sending.
    // Allow the final recognition result to reach the composer first.
    if (_dictationActive || listening) {
      try {
        await voice.stopListening();
      } catch (_) {
        // Sending must remain possible if recognition shutdown fails.
      } finally {
        _dictationActive = false;
        _dictationGeneration++;

        _dictationBaseText = '';
        _dictationCommitted = '';
        _dictationCurrent = '';

        if (mounted) {
          setState(() => listening = false);
        }
      }
    }

    final text = controller.text.trim();

    if (text.isEmpty) {
      if (_pendingAttachments.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Write a message before sending your files.'),
          ),
        );
      }
      return;
    }

    Uint8List? imageBytes;
    String? imageMimeType;

    if (_pendingAttachments.isNotEmpty) {
      if (_pendingAttachments.length != 1) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Please send one image at a time for image analysis.'),
          ),
        );
        return;
      }

      final attachment = _pendingAttachments.single;
      final extension = (attachment.file.extension ??
              (attachment.file.name.contains('.')
                  ? attachment.file.name.split('.').last
                  : ''))
          .toLowerCase();

      const imageMimeTypes = {
        'jpg': 'image/jpeg',
        'jpeg': 'image/jpeg',
        'png': 'image/png',
        'webp': 'image/webp',
      };

      imageMimeType = imageMimeTypes[extension];

      if (imageMimeType == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'TIVA currently analyses JPEG, PNG and WebP images up to 5 MB. '
              'Other file types are not supported yet.',
            ),
          ),
        );
        return;
      }

      try {
        imageBytes = attachment.previewBytes ??
            await attachment.file.readAsBytes();
      } catch (_) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('TIVA could not read that image. Please try again.'),
          ),
        );
        return;
      }

      if (imageBytes.isEmpty ||
          imageBytes.length > 5 * 1024 * 1024) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Images must be no larger than 5 MB.'),
          ),
        );
        return;
      }
    }

    final editingIndex = _editingMessageIndex;

    if (editingIndex != null &&
        (editingIndex < 0 || editingIndex >= messages.length)) {
      _cancelEditMessage();
      return;
    }

    if (editingIndex != null && _pendingAttachments.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Remove attachments before editing a message.'),
        ),
      );
      return;
    }

    final attachmentMetadata = _pendingAttachments.map((item) {
      final name = item.file.name;
      final extension = item.file.extension ??
          (name.contains('.') ? name.split('.').last : '');
      return <String, String>{
        'name': name,
        'extension': extension.toLowerCase(),
      };
    }).toList();

    controller.clear();

    String? localWarning;

    // Editing an existing message must not trigger another memory prompt.
    if (editingIndex == null) {
      try {
        await _confirmMemory(text);
      } catch (_) {
        localWarning =
            'Your message can still be sent, but the memory note could not be saved.';
      }
    }

    if (!mounted) return;

    setState(() {
      if (messages.isEmpty && conversationTitle == 'New conversation') {
        final clean = text.replaceAll(RegExp(r'\s+'), ' ').trim();
        conversationTitle =
            clean.length > 30 ? '${clean.substring(0, 30)}…' : clean;
      }

      if (editingIndex != null) {
        final originalSentAt = messages[editingIndex].sentAt ?? DateTime.now();
        messages[editingIndex] = _ChatMessage(
          'user', text, sentAt: originalSentAt,
        );
        messages.removeRange(editingIndex + 1, messages.length);
        _editingMessageIndex = null;
      } else {
        messages.add(_ChatMessage(
          'user',
          text,
          attachments: attachmentMetadata,
          sentAt: DateTime.now(),
        ));
      }

      sending = true;
      error = localWarning;
    });

    _scrollToBottom();

    var responseStarted = false;

    try {
      // Saving locally is attempted, but must not prevent the AI request.
      try {
        await _saveCurrent();
      } catch (_) {
        localWarning =
            'Your message was sent, but its conversation could not be saved locally.';
      }

      final payload = messages
          .map((m) => {'role': m.role, 'content': m.content})
          .toList();

      final savedMemories = await store.loadMemories();

      var reply = '';

      if (imageBytes != null && imageMimeType != null) {
        reply = await service.analyzeImage(
          imageBytes: imageBytes,
          mimeType: imageMimeType,
          prompt: text,
          mode: mode,
        );

        if (!mounted) return;

        setState(() {
          messages.add(_ChatMessage('assistant', reply));
          responseStarted = true;
        });

        _scrollToBottom();
      } else {
        await for (final chunk in service.sendMessageStream(
          payload,
          memories: savedMemories,
          mode: mode,
        )) {
          if (chunk.isEmpty) continue;

          reply += chunk;

          if (!mounted) return;

          setState(() {
            if (!responseStarted) {
              messages.add(_ChatMessage('assistant', reply));
              responseStarted = true;
            } else {
              messages[messages.length - 1] =
                  _ChatMessage('assistant', reply);
            }
          });

          _scrollToBottom();
        }
      }

      if (reply.trim().isEmpty) {
        throw AiServiceException(
          'TIVA ended the response without returning any text. Please try again.',
        );
      }

      if (!mounted) return;

      setState(() {
        sending = false;
        _pendingAttachments.clear();
        error = localWarning;
      });

      // A save failure after a complete response is a storage warning,
      // not an interrupted AI response.
      try {
        await _saveCurrent();
      } catch (_) {
        if (mounted) {
          setState(() {
            error = [
              localWarning,
              'TIVA replied, but the conversation could not be saved locally.'
            ].whereType<String>().join(' ');
          });
        }
      }

      // Notify only after the AI response stream completed successfully.
      // Notification errors must never affect chat or voice responses.
      try {
        await TivaNotificationService.instance.notifyAiResponse(reply);
      } catch (_) {
        // Keep the successful AI response intact.
      }

      if (voiceConversation) {
        try {
          await voice.speak(TivaSpeechNormalizer.normalize(reply));
        } catch (e) {
          if (mounted) {
            setState(() {
              error = [
                error,
                'TIVA speech failed: $e'
              ].whereType<String>().join(' ');
            });
          }
        }
      }
    } catch (e) {
      if (!mounted) return;

      final serviceError = e is AiServiceException ? e : null;

      setState(() {
        sending = false;

        if (serviceError != null &&
            !serviceError.showOriginalMessage) {
          error = null;
        } else {
          final message = serviceError?.message ??
              'Could not complete the request. Check the connection and try again.';

          error = responseStarted &&
                  messages.isNotEmpty &&
                  messages.last.role == 'assistant' &&
                  messages.last.content.isNotEmpty
              ? 'TIVA\'s response was interrupted. The partial response is shown above. $message'
              : message;
        }
      });

      // Preserve the user's message and any partial AI response when possible.
      try {
        await _saveCurrent();
      } catch (_) {
        // Do not replace the original request error with a storage error.
      }
    }

    _scrollToBottom();
  }

  Future<void> openLiveVoice() async {
    if (sending || !mounted) return;

    final initialMessages = messages
        .map((m) => {'role': m.role, 'content': m.content})
        .toList();

    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => VoiceScreen(
          initialMessages: initialMessages,
          mode: mode,
          onMessagesChanged: (updatedMessages) async {
            if (!mounted) return;
            final previousMessages = List<_ChatMessage>.from(messages);

            setState(() {
              messages
                ..clear()
                ..addAll(updatedMessages.asMap().entries.map((entry) {
                  final m = entry.value;
                  final role = m['role'] ?? '';
                  final previous = entry.key < previousMessages.length
                      ? previousMessages[entry.key] : null;
                  return _ChatMessage(
                    role,
                    m['content'] ?? '',
                    sentAt: previous != null && previous.role == role
                        ? previous.sentAt : DateTime.now(),
                  );
                }));

              if (conversationTitle == 'New conversation' &&
                  messages.isNotEmpty) {
                final firstUser = messages.firstWhere(
                  (m) => m.role == 'user',
                  orElse: () => const _ChatMessage('', ''),
                ).content;

                if (firstUser.isNotEmpty) {
                  final clean = firstUser.replaceAll(
                    RegExp(r'\s+'), ' ',
                  ).trim();
                  conversationTitle = clean.length > 30
                      ? '${clean.substring(0, 30)}…'
                      : clean;
                }
              }
            });

            await _saveCurrent();
            _scrollToBottom();
          },
        ),
      ),
    );

    if (mounted) {
      await _refreshConversations();
      _scrollToBottom();
    }
  }

  Future<void> startNewChat() async => _newConversation();

  Future<void> _newConversation() async {
    if (sending) return;
    setState(() {
      conversationId = _newId();
      conversationTitle = 'New conversation';
      _editingMessageIndex = null;
      _selectedMessageIndex = null;
      controller.clear();
      messages.clear();
      _pendingAttachments.clear();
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
    _dictationRestartScheduled = false;
    _dictationStartFailures = 0;
    _dictationListeningChecks = 0;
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

  void _scheduleDictationRestart(int generation) {
    if (!mounted ||
        !_dictationActive ||
        generation != _dictationGeneration ||
        _dictationRestartScheduled) {
      return;
    }

    _dictationRestartScheduled = true;

    Future.delayed(const Duration(milliseconds: 500), () async {
      if (!mounted ||
          generation != _dictationGeneration ||
          !_dictationActive) {
        return;
      }

      if (voice.isListening) {
        _dictationListeningChecks++;

        // Recover if Android leaves the previous recognition session stuck.
        if (_dictationListeningChecks >= 8) {
          try {
            await voice.stopListening();
          } catch (_) {
            // Continue recovery without displaying technical errors.
          }
          _dictationListeningChecks = 0;
        }

        _dictationRestartScheduled = false;
        _scheduleDictationRestart(generation);
        return;
      }

      _dictationRestartScheduled = false;
      _dictationListeningChecks = 0;

      // Preserve partial words before starting a fresh Android session.
      if (_dictationCurrent.trim().isNotEmpty) {
        _dictationCommitted = _mergeDictationText(
          _dictationCommitted,
          _dictationCurrent,
        );
        _dictationCurrent = '';

        final recognizedSpeech = TivaTranscriptNormalizer.normalize(
          _dictationCommitted,
        );
        final combined = [
          _dictationBaseText,
          recognizedSpeech,
        ].where((part) => part.isNotEmpty).join(' ');

        controller.value = TextEditingValue(
          text: combined,
          selection: TextSelection.collapsed(offset: combined.length),
        );
      }

      _dictationStartFailures++;
      if (_dictationStartFailures > 8) {
        _dictationActive = false;
        if (mounted) {
          setState(() => listening = false);
        }
        return;
      }

      await _listenDictationSegment(generation);
    });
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
      continuous: true,
      onResult: (words, isFinal) {
        if (!mounted ||
            !_dictationActive ||
            generation != _dictationGeneration) {
          return;
        }

        _dictationCurrent = words.trim();

        if (isFinal && _dictationCurrent.isNotEmpty) {
          _dictationCommitted = _mergeDictationText(
            _dictationCommitted,
            _dictationCurrent,
          );

          _dictationCurrent = '';
        }

        final recognizedSpeech = _mergeDictationText(
          _dictationCommitted,
          _dictationCurrent,
        );

        final combined = [
          _dictationBaseText,
          TivaTranscriptNormalizer.normalize(recognizedSpeech),
        ].where((part) => part.isNotEmpty).join(' ');

        setState(() {
          controller.value = TextEditingValue(
            text: combined,
            selection: TextSelection.collapsed(offset: combined.length),
          );
        });

      },
    );

    if (started &&
        segment == _dictationSegment &&
        _dictationActive &&
        generation == _dictationGeneration) {
      _dictationStartFailures = 0;
      _dictationListeningChecks = 0;
    } else if (!started &&
        segment == _dictationSegment &&
        _dictationActive &&
        generation == _dictationGeneration &&
        mounted) {
      _scheduleDictationRestart(generation);
    }
  }

  String _formatMessageSentDate(DateTime? sentAt) {
    if (sentAt == null) return 'Sent date unavailable';
    final value = sentAt.toLocal();
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    final hour = value.hour % 12 == 0 ? 12 : value.hour % 12;
    final minute = value.minute.toString().padLeft(2, '0');
    final period = value.hour < 12 ? 'AM' : 'PM';
    return '${value.day} ${months[value.month - 1]} ${value.year} • '
        '$hour:$minute $period';
  }

  Future<void> _showUserMessageActions(int index) async {
    if (index < 0 || index >= messages.length) return;
    final message = messages[index];
    if (message.role != 'user') return;

    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: TivaColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: TivaColors.muted.withValues(alpha: .45),
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 15, 10, 8),
                child: Row(
                  children: [
                    const Icon(Icons.schedule_rounded,
                        size: 17, color: TivaColors.cyan),
                    const SizedBox(width: 8),
                    Text(
                      _formatMessageSentDate(message.sentAt),
                      style: const TextStyle(
                        color: TivaColors.muted, fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: const Text('Edit'),
                enabled: !sending && message.attachments.isEmpty,
                onTap: sending || message.attachments.isNotEmpty
                    ? null : () => Navigator.pop(sheetContext, 'edit'),
              ),
              ListTile(
                leading: const Icon(Icons.select_all_rounded),
                title: const Text('Select'),
                onTap: () => Navigator.pop(sheetContext, 'select'),
              ),
              ListTile(
                leading: const Icon(Icons.copy_rounded),
                title: const Text('Copy'),
                onTap: () => Navigator.pop(sheetContext, 'copy'),
              ),
              ListTile(
                leading: const Icon(Icons.share_outlined),
                title: const Text('Share'),
                onTap: () => Navigator.pop(sheetContext, 'share'),
              ),
            ],
          ),
        ),
      ),
    );

    if (!mounted || action == null) return;

    switch (action) {
      case 'edit':
        await _beginEditMessage(index);
        break;
      case 'select':
        setState(() => _selectedMessageIndex = index);
        break;
      case 'copy':
        await _copyText(message.content, label: 'Prompt copied');
        break;
      case 'share':
        try {
          await SharePlus.instance.share(
            ShareParams(text: message.content, title: 'TIVA AI prompt'),
          );
        } catch (_) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Could not open the share menu.')),
            );
          }
        }
        break;
    }
  }

  Future<void> _copyText(String text, {String label = 'Copied to clipboard'}) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(label),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _copyConversation() async {
    if (messages.isEmpty) return;

    final transcript = messages.map((message) {
      final speaker = message.role == 'user' ? 'You' : 'TIVA';
      return '$speaker:\n${message.content}';
    }).join('\n\n');

    await _copyText(transcript, label: 'Conversation copied');
  }

  Future<void> _stopResponseSpeech() async {
    _responseSpeechGeneration++;

    if (mounted && _speakingMessageIndex != null) {
      setState(() => _speakingMessageIndex = null);
    }

    try {
      await voice.stopSpeaking();
    } catch (_) {
      // Sending and editing must continue if playback shutdown fails.
    }
  }

  Future<void> _toggleResponseSpeech(int index, String text) async {
    if (_speakingMessageIndex == index) {
      _responseSpeechGeneration++;
      setState(() => _speakingMessageIndex = null);
      await voice.stopSpeaking();
      return;
    }

    final generation = ++_responseSpeechGeneration;
    setState(() => _speakingMessageIndex = index);

    try {
      await voice.speak(TivaSpeechNormalizer.normalize(text));
    } catch (e) {
      if (mounted && _responseSpeechGeneration == generation) {
        setState(() => error = 'TIVA speech failed: $e');
      }
    } finally {
      if (mounted &&
          _responseSpeechGeneration == generation &&
          _speakingMessageIndex == index) {
        setState(() => _speakingMessageIndex = null);
      }
    }
  }

  Future<void> speakLatest() async {
    for (final message in messages.reversed) {
      if (message.role == 'assistant') {
        try {
          await voice.speak(TivaSpeechNormalizer.normalize(message.content));
        } catch (e) {
          if (mounted) {
            setState(() => error = 'TIVA speech failed: $e');
          }
        }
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



  Future<void> pickAttachments() async {
    await _pickAttachments();
  }

  Future<void> _pickAttachments() async {
    if (sending || _editingMessageIndex != null) return;

    try {
      final remaining = 5 - _pendingAttachments.length;

      if (remaining <= 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('You can select up to 5 files.')),
        );
        return;
      }

      final selected = await FilePicker.pickFiles(
        type: FileType.any,
        dialogTitle: 'Select files for TIVA',
      );

      if (!mounted || selected.isEmpty) return;

      final additions = <_PickedAttachment>[];
      final rejected = <String>[];

      for (final file in selected) {
        if (additions.length >= remaining) {
          rejected.add(file.name);
          continue;
        }

        final knownLength = file.lengthSync();
        final length = knownLength ?? await file.length() ?? 0;

        if (length > 10 * 1024 * 1024) {
          rejected.add('${file.name} (larger than 10 MB)');
          continue;
        }

        final extension = (file.extension ??
                (file.name.contains('.')
                    ? file.name.split('.').last
                    : ''))
            .toLowerCase();

        const imageExtensions = {
          'jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp',
        };

        Uint8List? preview;

        // Load only small image previews into memory.
        // Document bytes are not loaded or persisted here.
        if (imageExtensions.contains(extension) &&
            length <= 2 * 1024 * 1024) {
          try {
            preview = await file.readAsBytes();
          } catch (_) {
            preview = null;
          }
        }

        additions.add(
          _PickedAttachment(
            file: file,
            previewBytes: preview,
          ),
        );
      }

      if (!mounted) return;

      setState(() => _pendingAttachments.addAll(additions));

      if (rejected.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '${rejected.length} file(s) skipped. Maximum: 5 files, 10 MB each.',
            ),
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not open or read the selected files.'),
        ),
      );
    }
  }

  void _removeAttachment(int index) {
    if (index < 0 || index >= _pendingAttachments.length) return;
    setState(() => _pendingAttachments.removeAt(index));
  }

  Widget _buildAttachmentTray() {
    if (_pendingAttachments.isEmpty) {
      return const SizedBox.shrink();
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'ATTACHED FILES (${_pendingAttachments.length}/5)',
            style: const TextStyle(
              color: TivaColors.cyan,
              fontSize: 10,
              fontWeight: FontWeight.w700,
              letterSpacing: 1,
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 78,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _pendingAttachments.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final item = _pendingAttachments[index];
                final name = item.file.name;
                final isImage = item.previewBytes != null;

                return Container(
                  width: 220,
                  padding: const EdgeInsets.all(7),
                  decoration: BoxDecoration(
                    color: const Color(0xFF202020),
                    borderRadius: BorderRadius.circular(13),
                    border: Border.all(
                      color: TivaColors.cyan.withValues(alpha: .25),
                    ),
                  ),
                  child: Row(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: isImage
                            ? Image.memory(
                                item.previewBytes!,
                                width: 48,
                                height: 48,
                                fit: BoxFit.cover,
                              )
                            : Container(
                                width: 48,
                                height: 48,
                                color: TivaColors.cyan.withValues(alpha: .10),
                                child: Icon(
                                  Icons.insert_drive_file_outlined,
                                  color: TivaColors.cyan,
                                  size: 25,
                                ),
                              ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: TivaColors.text,
                            fontSize: 11,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Remove $name',
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _removeAttachment(index),
                        icon: const Icon(
                          Icons.close_rounded,
                          size: 18,
                          color: TivaColors.muted,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 5),
          const Text(
            'One JPEG, PNG or WebP image up to 5 MB can be analysed. Other file contents are not sent to TIVA yet.',
            style: TextStyle(
              color: TivaColors.muted,
              fontSize: 10,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 5, 14, 5),
          child: Row(
            children: [
              DropdownButton<String>(
                value: mode,
                underline: const SizedBox.shrink(),
                dropdownColor: TivaColors.surface,
                style: const TextStyle(
                  color: TivaColors.text,
                  fontSize: 13,
                ),
                items: const [
                  DropdownMenuItem(
                    value: 'companion',
                    child: Text('Companion'),
                  ),
                  DropdownMenuItem(
                    value: 'jokes',
                    child: Text('Jokes & Fun'),
                  ),
                  DropdownMenuItem(
                    value: 'coding',
                    child: Text('Coding'),
                  ),
                  DropdownMenuItem(
                    value: 'research',
                    child: Text('Research'),
                  ),
                ],
                onChanged: sending
                    ? null
                    : (value) => setState(
                          () => mode = value ?? 'companion',
                        ),
              ),
              const Spacer(),
              IconButton(
                tooltip: 'Conversation history',
                onPressed: _showHistory,
                icon: const Icon(Icons.history_rounded),
              ),
              PopupMenuButton<String>(
                tooltip: 'More options',
                onSelected: (value) {
                  if (value == 'voice') {
                    setState(() {
                      voiceConversation = !voiceConversation;
                    });
                  } else if (value == 'copy') {
                    _copyConversation();
                  } else if (value == 'speak') {
                    speakLatest();
                  } else if (value == 'delete') {
                    clearCurrentConversation();
                  }
                },
                itemBuilder: (context) => [
                  PopupMenuItem(
                    value: 'voice',
                    child: Text(
                      voiceConversation
                          ? 'Turn off voice replies'
                          : 'Turn on voice replies',
                    ),
                  ),
                  if (messages.isNotEmpty) ...[
                    const PopupMenuItem(
                      value: 'copy',
                      child: Text('Copy conversation'),
                    ),
                    const PopupMenuItem(
                      value: 'speak',
                      child: Text('Speak latest reply'),
                    ),
                    const PopupMenuItem(
                      value: 'delete',
                      child: Text('Delete conversation'),
                    ),
                  ],
                ],
                icon: const Icon(Icons.more_horiz_rounded),
              ),
            ],
          ),
        ),

        Expanded(
          child: loadingHistory
              ? const Center(
                  child: CircularProgressIndicator(
                    color: TivaColors.cyan,
                  ),
                )
              : messages.isEmpty
                  ? _emptyState()
                  : ListView.builder(
                      controller: scrollController,
                      padding: const EdgeInsets.fromLTRB(17, 15, 17, 22),
                      itemCount: messages.length +
                          (sending &&
                                  (messages.isEmpty ||
                                      messages.last.role != 'assistant')
                              ? 1
                              : 0),
                      itemBuilder: (context, index) {
                        if (index == messages.length) {
                          return const _Bubble(
                            isUser: false,
                            text: 'TIVA is thinking…',
                          );
                        }

                        final message = messages[index];
                        final isUser = message.role == 'user';

                        return _Bubble(
                          isUser: isUser,
                          text: message.content,
                          attachments: message.attachments,
                          onLongPress: isUser
                              ? () => _showUserMessageActions(index)
                              : null,
                          selectable: _selectedMessageIndex == index,
                          onCopy: isUser
                              ? null
                              : () => _copyText(message.content),
                          onSpeak: isUser
                              ? null
                              : () => _toggleResponseSpeech(index, message.content),
                          isSpeaking: !isUser &&
                              _speakingMessageIndex == index,
                          onCopyCode: isUser
                              ? null
                              : (code) => _copyText(
                                    code,
                                    label: 'Code copied',
                                  ),
                        );
                      },
                    ),
        ),

        if (_editingMessageIndex != null)
          Container(
            margin: const EdgeInsets.fromLTRB(14, 5, 14, 2),
            padding: const EdgeInsets.symmetric(
              horizontal: 13,
              vertical: 8,
            ),
            decoration: BoxDecoration(
              color: TivaColors.cyan.withValues(alpha: .09),
              borderRadius: BorderRadius.circular(13),
              border: Border.all(
                color: TivaColors.cyan.withValues(alpha: .25),
              ),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.edit_outlined,
                  size: 17,
                  color: TivaColors.cyan,
                ),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Editing message',
                    style: TextStyle(
                      color: TivaColors.cyan,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: sending ? null : _cancelEditMessage,
                  child: const Text('Cancel'),
                ),
              ],
            ),
          ),

        _buildAttachmentTray(),

        Padding(
          padding: const EdgeInsets.fromLTRB(12, 7, 12, 13),
          child: Container(
            padding: const EdgeInsets.fromLTRB(7, 5, 7, 5),
            decoration: BoxDecoration(
              color: const Color(0xFF191919),
              borderRadius: BorderRadius.circular(27),
              border: Border.all(
                color: Colors.white.withValues(alpha: .10),
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    IconButton(
                      tooltip: 'Add attachment',
                      onPressed: sending || _editingMessageIndex != null
                          ? null
                          : _pickAttachments,
                      icon: const Icon(
                        Icons.add_rounded,
                        color: TivaColors.text,
                      ),
                    ),
                    Expanded(
                      child: TextField(
                        controller: controller,
                        minLines: 1,
                        maxLines: 5,
                        textInputAction: TextInputAction.send,
                        onSubmitted: (_) => send(),
                        decoration: InputDecoration(
                          hintText: listening
                              ? 'Listening…'
                              : 'Message TIVA',
                          filled: false,
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 13,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                Row(
                  children: [
                    const Spacer(),
                    IconButton(
                      tooltip: listening ? 'Stop listening' : 'Voice input',
                      onPressed: sending ? null : toggleListening,
                      icon: Icon(
                        listening
                            ? Icons.mic_rounded
                            : Icons.mic_none_rounded,
                        color: listening
                            ? TivaColors.pink
                            : TivaColors.muted,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Start Live Voice',
                      onPressed: sending ? null : openLiveVoice,
                      icon: const Icon(
                        Icons.graphic_eq_rounded,
                        color: TivaColors.cyan,
                      ),
                    ),
                    Container(
                      decoration: const BoxDecoration(
                        shape: BoxShape.circle,
                        color: TivaColors.mint,
                      ),
                      child: IconButton(
                        tooltip: 'Send message',
                        onPressed: sending ? null : send,
                        icon: const Icon(
                          Icons.arrow_upward_rounded,
                          color: Colors.black,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _emptyState() {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(22, 30, 22, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 13,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  color: TivaColors.mint.withValues(alpha: .10),
                  borderRadius: BorderRadius.circular(30),
                  border: Border.all(
                    color: TivaColors.mint.withValues(alpha: .22),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.auto_awesome_rounded,
                      size: 15,
                      color: TivaColors.mint,
                    ),
                    const SizedBox(width: 7),
                    const Text(
                      'TIVA AI',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.2,
                        color: TivaColors.text,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 23),
            const Text(
              'Ready when you are.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 27,
                fontWeight: FontWeight.w800,
                letterSpacing: -.8,
                color: TivaColors.text,
              ),
            ),
            const SizedBox(height: 9),
            const Text(
              'What would you like to understand, create or explore today?',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                height: 1.5,
                color: TivaColors.muted,
              ),
            ),
            const SizedBox(height: 30),
            _suggestion(
              Icons.lightbulb_outline_rounded,
              'Explain something',
              'Understand difficult topics step by step',
              'Explain a difficult topic clearly, step by step.',
            ),
            const SizedBox(height: 12),
            _suggestion(
              Icons.code_rounded,
              'Write or fix code',
              'Build projects and solve coding problems',
              'Help me write and debug code. Explain the solution.',
            ),
            const SizedBox(height: 12),
            _suggestion(
              Icons.travel_explore_rounded,
              'Research a topic',
              'Explore information and discover answers',
              'Research a topic and give me a clear, structured explanation.',
            ),
          ],
        ),
      ),
    );
  }

  Widget _suggestion(
    IconData icon,
    String title,
    String subtitle,
    String prompt,
  ) {
    return Material(
      color: const Color(0xFF171717),
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: sending ? null : () => submitPrompt(prompt),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(
            horizontal: 15,
            vertical: 15,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: Colors.white.withValues(alpha: .09),
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 43,
                height: 43,
                decoration: BoxDecoration(
                  color: TivaColors.mint.withValues(alpha: .11),
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Icon(
                  icon,
                  size: 22,
                  color: TivaColors.mint,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: TivaColors.text,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        fontSize: 11,
                        height: 1.35,
                        color: TivaColors.muted,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(
                Icons.arrow_forward_ios_rounded,
                size: 13,
                color: TivaColors.muted.withValues(alpha: .8),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  final bool isUser;
  final String text;
  final List<Map<String, String>> attachments;
  final VoidCallback? onLongPress;
  final bool selectable;
  final VoidCallback? onCopy;
  final VoidCallback? onSpeak;
  final bool isSpeaking;
  final ValueChanged<String>? onCopyCode;

  const _Bubble({
    required this.isUser,
    required this.text,
    this.attachments = const [],
    this.onLongPress,
    this.selectable = false,
    this.onCopy,
    this.onSpeak,
    this.isSpeaking = false,
    this.onCopyCode,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onLongPress: onLongPress,
      behavior: HitTestBehavior.opaque,
      child: Align(
      alignment: isUser
          ? Alignment.centerRight
          : Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.sizeOf(context).width * .88,
        ),
        margin: const EdgeInsets.only(bottom: 20),
        padding: isUser
            ? const EdgeInsets.symmetric(
                horizontal: 15,
                vertical: 11,
              )
            : EdgeInsets.zero,
        decoration: isUser
            ? BoxDecoration(
                color: const Color(0xFF24332D),
                borderRadius: BorderRadius.circular(21),
              )
            : null,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isUser && attachments.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: attachments.map((attachment) {
                    return Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: .08),
                        borderRadius: BorderRadius.circular(9),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.insert_drive_file_outlined,
                            size: 14,
                            color: TivaColors.cyan,
                          ),
                          const SizedBox(width: 5),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 170),
                            child: Text(
                              attachment['name'] ?? 'Attachment',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 11,
                                color: TivaColors.text,
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  }).toList(),
                ),
              ),
            if (isUser && selectable)
              SelectableText(
                text,
                style: const TextStyle(
                  fontSize: 14,
                  height: 1.5,
                  color: TivaColors.text,
                ),
              )
            else if (isUser)
              Text(
                text,
                style: const TextStyle(
                  fontSize: 14,
                  height: 1.5,
                  color: TivaColors.text,
                ),
              )
            else
              _MarkdownContent(
                text: text,
                onCopyCode: onCopyCode,
              ),
            if (!isUser && onCopy != null && onSpeak != null) ...[
              const SizedBox(height: 7),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: 'Copy response',
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints(
                      minWidth: 36,
                      minHeight: 36,
                    ),
                    padding: EdgeInsets.zero,
                    onPressed: onCopy,
                    icon: const Icon(
                      Icons.copy_rounded,
                      size: 17,
                      color: TivaColors.muted,
                    ),
                  ),
                  IconButton(
                    tooltip: isSpeaking ? 'Stop reading' : 'Read response aloud',
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints(
                      minWidth: 36,
                      minHeight: 36,
                    ),
                    padding: EdgeInsets.zero,
                    onPressed: onSpeak,
                    icon: Icon(
                      isSpeaking ? Icons.stop_rounded : Icons.volume_up_rounded,
                      size: 19,
                      color: isSpeaking ? TivaColors.cyan : TivaColors.muted,
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
      ),
    );
  }
}

class _MarkdownSegment {
  final String? prose;
  final String? code;
  final String language;

  const _MarkdownSegment.prose(this.prose)
      : code = null,
        language = '';

  const _MarkdownSegment.code(this.code, this.language)
      : prose = null;
}

class _MarkdownContent extends StatelessWidget {
  final String text;
  final ValueChanged<String>? onCopyCode;

  const _MarkdownContent({
    required this.text,
    this.onCopyCode,
  });

  List<_MarkdownSegment> _splitContent() {
    final lines = text.split('\n');
    final segments = <_MarkdownSegment>[];
    final prose = <String>[];

    void flushProse() {
      final value = prose.join('\n').trim();
      if (value.isNotEmpty) {
        segments.add(_MarkdownSegment.prose(value));
      }
      prose.clear();
    }

    var index = 0;

    while (index < lines.length) {
      final opening = RegExp(r'^(`{3,}|~{3,})(.*)$')
          .firstMatch(lines[index].trimLeft());

      if (opening == null) {
        prose.add(lines[index]);
        index++;
        continue;
      }

      final fence = opening.group(1)!;
      final language = opening.group(2)!.trim();
      final closingPattern = RegExp(
        '^${RegExp.escape(fence[0])}{${fence.length},}[ \\t]*\$',
      );

      var closing = index + 1;

      while (closing < lines.length &&
          !closingPattern.hasMatch(lines[closing].trimLeft())) {
        closing++;
      }

      flushProse();

      final codeLines = lines.sublist(
        index + 1,
        closing < lines.length ? closing : lines.length,
      );

      segments.add(
        _MarkdownSegment.code(codeLines.join('\n'), language),
      );

      index = closing < lines.length ? closing + 1 : lines.length;
    }

    flushProse();
    return segments;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    final markdownStyle = MarkdownStyleSheet.fromTheme(theme).copyWith(
      p: const TextStyle(
        fontSize: 14,
        height: 1.48,
        color: Colors.white,
      ),
      pPadding: EdgeInsets.zero,
      h1: const TextStyle(
        fontSize: 21,
        height: 1.35,
        fontWeight: FontWeight.w800,
        color: TivaColors.cyan,
      ),
      h2: const TextStyle(
        fontSize: 18,
        height: 1.4,
        fontWeight: FontWeight.w700,
        color: TivaColors.cyan,
      ),
      h3: const TextStyle(
        fontSize: 16,
        height: 1.4,
        fontWeight: FontWeight.w700,
        color: Colors.white,
      ),
      code: const TextStyle(
        fontSize: 13,
        fontFamily: 'monospace',
        color: TivaColors.mint,
        backgroundColor: Color(0x3320D6B5),
      ),
    );

    final segments = _splitContent();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final segment in segments)
          if (segment.prose != null)
            MarkdownBody(
              data: segment.prose!,
              selectable: true,
              styleSheet: markdownStyle,
            )
          else
            _CodeBlock(
              code: segment.code!,
              language: segment.language,
              onCopy: onCopyCode,
            ),
      ],
    );
  }
}

class _CodeBlock extends StatelessWidget {
  final String code;
  final String language;
  final ValueChanged<String>? onCopy;

  const _CodeBlock({
    required this.code,
    required this.language,
    this.onCopy,
  });

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    margin: const EdgeInsets.symmetric(vertical: 9),
    decoration: BoxDecoration(
      color: const Color(0xFF101820),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(
        color: TivaColors.cyan.withValues(alpha: .22),
      ),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 5, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  language.isEmpty ? 'CODE' : language.toUpperCase(),
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.1,
                    color: TivaColors.cyan,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Copy code',
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints(
                  minWidth: 36,
                  minHeight: 36,
                ),
                padding: EdgeInsets.zero,
                onPressed: onCopy == null ? null : () => onCopy!(code),
                icon: const Icon(Icons.copy_rounded, size: 17),
              ),
            ],
          ),
        ),
        const Divider(height: 1, color: Color(0x3348DDEB)),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.all(12),
          child: SelectableText(
            code,
            style: const TextStyle(
              fontSize: 12.5,
              height: 1.5,
              fontFamily: 'monospace',
              color: Color(0xFFE5EDF5),
            ),
          ),
        ),
      ],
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
