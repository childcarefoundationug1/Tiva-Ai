import 'dart:typed_data';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:path_provider/path_provider.dart';
import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../theme/tiva_theme.dart';
import '../services/ai_service.dart';
import '../services/office_attachment_extractor.dart';
import '../services/image_attachment_extractor.dart';
import '../services/attachment_analysis_service.dart';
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
  final String? imagePath;
  final bool isGeneratingImage;

  const _ChatMessage(
    this.role,
    this.content, {
    this.attachments = const [],
    this.sentAt,
    this.imagePath,
    this.isGeneratingImage = false,
  });
}

class _PickedAttachment {
  final PlatformFile? file;
  final String name;
  final String? extension;
  final int size;
  final Uint8List? previewBytes;
  final String? sourcePath;

  _PickedAttachment({required PlatformFile file})
    : file = file,
      previewBytes = null,
      sourcePath = file.path,
      name = file.name,
      extension = file.extension,
      size = file.lengthSync() ?? 0;

  const _PickedAttachment.restored({
    required this.name,
    required this.size,
    required this.extension,
    required this.previewBytes,
    this.sourcePath,
  }) : file = null;

  Future<int> getLength() async {
    final source = file;
    if (source != null) {
      final knownLength = source.lengthSync();
      return knownLength ?? await source.length() ?? size;
    }

    final path = sourcePath;
    if (path != null) return File(path).length();

    return size;
  }

  Future<Uint8List> readOriginalBytes() async {
    final path = sourcePath;
    if (path != null) return File(path).readAsBytes();

    final source = file;
    if (source == null) {
      throw StateError('Attachment has no readable original source.');
    }

    return source.readAsBytes();
  }
}

PopupMenuItem<String> _attachmentMenuItem(
  String value,
  String label,
  String iconPath,
) {
  return PopupMenuItem<String>(
    value: value,
    height: 46,
    padding: const EdgeInsets.symmetric(horizontal: 14),
    child: SizedBox(
      width: 142,
      child: Row(
        children: [
          SvgPicture.asset(
            iconPath,
            width: 21,
            height: 21,
          ),
          const SizedBox(width: 12),
          Text(
            label,
            style: const TextStyle(
              color: Color(0xFFF4F7F3),
              fontSize: 13,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    ),
  );
}

class ChatScreen extends StatefulWidget {
  final VoidCallback? onAddAction;

  const ChatScreen({super.key, this.onAddAction});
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
  int? _retryMessageIndex;
  int? _retryAssistantIndex;
  int? _offlineMessageIndex;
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

    if (oldLower == newLower || oldLower.endsWith(' $newLower')) {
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

    return [oldText, ...newWords.skip(overlap)].join(' ');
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
    _retryMessageIndex = null;
    _retryAssistantIndex = null;
    _offlineMessageIndex = null;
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
              final savedAttachments = (m['attachments'] as List? ?? const [])
                  .whereType<Map>()
                  .map(
                    (a) => <String, String>{
                      'name': a['name']?.toString() ?? '',
                      'extension': a['extension']?.toString() ?? '',
                      if (a['path'] is String) 'path': a['path'].toString(),
                    },
                  )
                  .where((a) => a['name']!.isNotEmpty)
                  .toList();

              final savedContent = m['content']?.toString() ?? '';
              final wasGeneratingImage =
                  savedContent == 'Creating your image…' &&
                  m['imagePath'] == null;

              return _ChatMessage(
                m['role']?.toString() ?? '',
                wasGeneratingImage
                    ? 'Image generation was interrupted. Please try again.'
                    : savedContent,
                attachments: savedAttachments,
                sentAt: DateTime.tryParse(m['sentAt']?.toString() ?? ''),
                imagePath: m['imagePath']?.toString(),
                isGeneratingImage: false,
              );
            })
            .where(
              (message) =>
                  message.content.isNotEmpty ||
                  message.imagePath != null ||
                  message.attachments.isNotEmpty,
            ),
      );
  }

  Future<void> _refreshConversations() async {
    conversations = await store.loadConversations();
    if (mounted) setState(() {});
  }

  Future<void> _saveCurrent() async {
    final payload = messages
        .map(
          (m) => <String, dynamic>{
            'role': m.role,
            'content': m.content,
            if (m.sentAt != null) 'sentAt': m.sentAt!.toIso8601String(),
            if (m.attachments.isNotEmpty) 'attachments': m.attachments,
            if (m.imagePath != null) 'imagePath': m.imagePath,
          },
        )
        .toList();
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
      if (at >= 0) {
        note = text.substring(at + trigger.length).trim();
        break;
      }
    }
    if (note == null || note.isEmpty || !mounted) return false;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: TivaColors.surface,
        title: const Text('Save this to TIVA memory?'),
        content: Text('TIVA can keep this note on your device:\n\n“$note”'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Not now'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Save note'),
          ),
        ],
      ),
    );
    if (accepted == true) {
      await store.addMemory(note);
      return true;
    }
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

  bool _isImageGenerationPrompt(String value, {bool hasReferences = false}) {
    final prompt = value.trim().toLowerCase();
    if (prompt.isEmpty) return false;

    // Keep ordinary informational questions in normal chat.
    if (RegExp(r'^(how|what|why|when|where|explain|describe|tell me about)\b')
        .hasMatch(prompt)) {
      return false;
    }

    // With attached images, recognize natural conversational
    // editing instructions, including questions and polite requests.
    if (hasReferences &&
        RegExp(
          r'^(?:(?:hey\s+tiva|tiva[,]?)\s+)?'
          r'(?:(?:please|kindly)\s+)?'
          r'(?:(?:(?:can|could|would)\s+you|'
          r'i\s+want\s+you\s+to)\s+)?'
          r'(?:(?:please|kindly)\s+)?'
          r'(change|edit|modify|transform|restyle|redesign|'
          r'replace|remove|add|alter|retouch|enhance|'
          r'crop|recolour|recolor|turn|brighten|darken|'
          r'blur|sharpen|restore|upscale|make)\b',
        ).hasMatch(prompt)) {
      return true;
    }

    // Recognize direct image-generation instructions.
    final directAction = RegExp(
      r'^(?:(?:hey\s+tiva|tiva[,]?)\s+)?'
      r'(?:(?:please)\s+)?'
      r'(?:(?:can|could|would)\s+you\s+)?'
      r'(?:(?:please)\s+)?'
      r'(create|generate|make|draw|paint|illustrate|design|render)\b',
    );

    if (!directAction.hasMatch(prompt)) return false;

    // Drawing, painting and illustrating explicitly request visual output.
    if (RegExp(r'\b(draw|paint|illustrate)\b').hasMatch(prompt)) {
      return true;
    }

    // Explicit image formats and visual-production terminology.
    final imageTerms = RegExp(
      r'\b(image|picture|photo|photograph|portrait|illustration|'
      r'artwork|wallpaper|logo|icon|poster|drawing|visual|'
      r'landscape|sunset|sunrise|cityscape|character|'
      r'anime|watercolor|sketch|render|graphic|banner|'
      r'background|cover art|album cover|thumbnail)\b',
    );

    if (imageTerms.hasMatch(prompt)) return true;

    // Keep ordinary documents and planning requests in normal chat.
    final nonVisualRequests = RegExp(
      r'\b(timetable|schedule|business plan|study plan|garden plan|lesson plan|'
      r'meal plan|report|essay|resume|spreadsheet|budget|code|'
      r'table of data)\b',
    );

    if (nonVisualRequests.hasMatch(prompt)) return false;

    // Recognize visual subjects in natural prompts such as
    // "Create a beautiful cat sitting in a garden".
    final visualSubjects = RegExp(
      r'\b(cat|kitten|dog|puppy|lion|tiger|elephant|'
      r'giraffe|zebra|horse|bird|eagle|parrot|butterfly|'
      r'fish|dolphin|whale|rabbit|wolf|fox|bear|deer|'
      r'person|people|man|woman|boy|girl|baby|child|'
      r'king|queen|warrior|hero|villain|angel|dragon|'
      r'robot|alien|monster|princess|superhero|'
      r'house|home|building|castle|palace|tower|'
      r'church|mosque|temple|school|bridge|stadium|'
      r'car|truck|bus|motorcycle|bicycle|airplane|'
      r'helicopter|ship|boat|train|spaceship|'
      r'flower|rose|tulip|tree|forest|garden|'
      r'mountain|beach|ocean|river|waterfall|'
      r'village|city|cityscape|skyline|'
      r'planet|galaxy|universe|moon|earth|'
      r'coffee cup|chair|table|watch|shoe|dress|'
      r'cake|food|fruit|'
      r'fantasy world|futuristic city|'
      r'abstract art)\b',
    );

    if (visualSubjects.hasMatch(prompt)) return true;

    // Recognize explicit visual styles when paired with an image request.
    final visualStyle = RegExp(
      r'\b(photorealistic|cinematic|anime-style|anime|'
      r'digital art|watercolor|oil painting|3d render|'
      r'pencil sketch|concept art|fantasy illustration)\b',
    );

    return visualStyle.hasMatch(prompt);
  }

  Future<Uint8List> _resizeReferenceImage({
    String? sourcePath,
    Uint8List? bytes,
    required int maxBytes,
    int maxDimension = 511,
  }) async {
    if ((sourcePath == null) == (bytes == null)) {
      throw ArgumentError(
        'Provide exactly one image source: a file path or image bytes.',
      );
    }

    final dimensions = <int>[
      maxDimension,
      384,
      256,
      192,
      128,
      96,
      64,
    ].where((value) => value <= maxDimension).toSet().toList();

    for (final dimension in dimensions) {
      ui.Codec? codec;
      ui.FrameInfo? frame;

      try {
        final buffer = sourcePath != null
            ? await ui.ImmutableBuffer.fromFilePath(sourcePath)
            : await ui.ImmutableBuffer.fromUint8List(bytes!);

        codec = await ui.instantiateImageCodecWithSize(
          buffer,
          getTargetSize: (width, height) {
            if (width <= 0 || height <= 0) {
              throw StateError('Invalid image dimensions.');
            }

            final longestSide = width > height ? width : height;
            final scale = longestSide > dimension
                ? dimension / longestSide
                : 1.0;

            return ui.TargetImageSize(
              width: (width * scale).round().clamp(1, dimension).toInt(),
              height: (height * scale).round().clamp(1, dimension).toInt(),
            );
          },
        );

        frame = await codec.getNextFrame();

        final data = await frame.image.toByteData(
          format: ui.ImageByteFormat.png,
        );

        if (data == null) {
          throw StateError('Could not encode the resized image.');
        }

        final result = data.buffer.asUint8List(
          data.offsetInBytes,
          data.lengthInBytes,
        );

        if (result.length <= maxBytes) {
          return result;
        }
      } finally {
        frame?.image.dispose();
        codec?.dispose();
      }
    }

    throw FormatException(
      'The image could not be reduced enough to meet the processing limit.',
    );
  }

  Future<void> _generateImageFromPrompt(
    String prompt, {
    List<_PickedAttachment>? referenceAttachments,
    List<Map<String, String>> existingReferenceMetadata = const [],
  }) async {
    if (sending || !mounted) return;

    if (prompt.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Describe the image you want TIVA to create.'),
        ),
      );
      return;
    }

    if (prompt.length > 2048) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Image prompts must not exceed 2048 characters.'),
        ),
      );
      return;
    }

    if (_editingMessageIndex != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Finish editing your message before generating an image.',
          ),
        ),
      );
      return;
    }

    if (_dictationActive || listening) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Stop voice input before generating an image.'),
        ),
      );
      return;
    }

    const supportedReferenceExtensions = {'jpg', 'jpeg', 'png', 'webp'};

    final attachmentsToGenerate = referenceAttachments ?? _pendingAttachments;

    if (attachmentsToGenerate.length > 4) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Image generation supports up to four reference images.',
          ),
        ),
      );
      return;
    }

    if (referenceAttachments != null &&
        existingReferenceMetadata.length != attachmentsToGenerate.length) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('The saved reference image information is incomplete.'),
        ),
      );
      return;
    }

    final referenceImages = <Uint8List>[];
    final attachmentMetadata = <Map<String, String>>[];

    if (attachmentsToGenerate.isNotEmpty) {
      try {
        final appDirectory = await getApplicationDocumentsDirectory();
        final attachmentDirectory = Directory(
          '${appDirectory.path}/chat_attachments',
        );
        await attachmentDirectory.create(recursive: true);

        var totalReferenceBytes = 0;

        for (var index = 0; index < attachmentsToGenerate.length; index++) {
          final item = attachmentsToGenerate[index];
          final name = item.name;
          final extension =
              (item.extension ??
                      (name.contains('.') ? name.split('.').last : ''))
                  .toLowerCase();

          if (!supportedReferenceExtensions.contains(extension)) {
            throw FormatException(
              'Reference images must be JPEG, PNG or WebP: $name',
            );
          }

          final originalLength = await item.getLength();

          if (originalLength <= 0) {
            throw FormatException('The image is empty: $name');
          }

          Uint8List? fallbackBytes;

          if (item.sourcePath == null) {
            fallbackBytes = await item.readOriginalBytes();

            if (fallbackBytes.isEmpty) {
              throw FormatException('The image is empty: $name');
            }
          }

          if (referenceAttachments != null) {
            attachmentMetadata.add(
              Map<String, String>.from(existingReferenceMetadata[index]),
            );
          } else {
            final safeName = name.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');

            final storedFile = File(
              '${attachmentDirectory.path}/'
              '${DateTime.now().microsecondsSinceEpoch}_${index}_$safeName',
            );

            if (item.sourcePath != null) {
              await File(item.sourcePath!).copy(storedFile.path);
            } else {
              await storedFile.writeAsBytes(fallbackBytes!, flush: true);
            }

            attachmentMetadata.add({
              'name': name,
              'extension': extension,
              'path': storedFile.path,
            });
          }

          final pngBytes = await _resizeReferenceImage(
            sourcePath: item.sourcePath,
            bytes: fallbackBytes,
            maxBytes: 1200 * 1024,
            maxDimension: 511,
          );

          totalReferenceBytes += pngBytes.length;

          if (totalReferenceBytes > 4 * 1024 * 1024) {
            throw const FormatException(
              'The combined reference images exceed the 4 MB limit.',
            );
          }

          referenceImages.add(pngBytes);
        }
      } catch (e) {
        if (!mounted) return;

        final message = e is FormatException
            ? e.message.toString()
            : 'TIVA could not prepare the reference image. Please try again.';

        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(message)));
        return;
      }
    }

    if (!mounted) return;

    controller.clear();

    late int generationMessageIndex;

    setState(() {
      if (messages.isEmpty && conversationTitle == 'New conversation') {
        final clean = prompt.replaceAll(RegExp(r'\s+'), ' ').trim();
        conversationTitle = clean.isEmpty
            ? 'Image conversation'
            : clean.length > 30
            ? '${clean.substring(0, 30)}…'
            : clean;
      }

      messages.add(
        _ChatMessage(
          'user',
          prompt,
          attachments: attachmentMetadata,
          sentAt: DateTime.now(),
        ),
      );

      if (referenceAttachments == null) {
        _pendingAttachments.clear();
      }

      messages.add(
        _ChatMessage(
          'assistant',
          'Creating your image…',
          sentAt: DateTime.now(),
          isGeneratingImage: true,
        ),
      );

      generationMessageIndex = messages.length - 1;
      sending = true;
      error = null;
    });

    _scrollToBottom();

    try {
      try {
        await _saveCurrent();
      } catch (_) {
        // Generation must continue if local history saving fails.
      }

      final bytes = await service.generateImage(
        prompt,
        referenceImages: referenceImages,
      );

      if (!mounted) return;

      final directory = await getApplicationDocumentsDirectory();
      final imageDirectory = Directory('${directory.path}/generated_images');

      await imageDirectory.create(recursive: true);

      final filename =
          'tiva_image_${DateTime.now().microsecondsSinceEpoch}.jpg';
      final imageFile = File('${imageDirectory.path}/$filename');

      await imageFile.writeAsBytes(bytes, flush: true);

      if (!mounted) return;

      setState(() {
        messages[generationMessageIndex] = _ChatMessage(
          'assistant',
          'Generated image',
          sentAt: DateTime.now(),
          imagePath: imageFile.path,
        );

        sending = false;
        error = null;
      });

      _scrollToBottom();

      try {
        await _saveCurrent();
      } catch (_) {
        if (mounted) {
          const warning =
              'Image generated, but conversation history could not be saved.';
          setState(() => error = warning);
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text(warning)));
        }
      }
    } catch (e) {
      if (!mounted) return;

      final serviceError = e is AiServiceException ? e : null;

      final message = serviceError?.isOffline == true
          ? 'No internet connection. Check your connection and try again.'
          : serviceError != null && !serviceError.showOriginalMessage
          ? 'TIVA could not generate the image. Please try again.'
          : serviceError?.message ??
                'Image generation failed. Please try again.';

      setState(() {
        messages[generationMessageIndex] = _ChatMessage(
          'assistant',
          message,
          sentAt: DateTime.now(),
        );
        sending = false;
        error = message;
      });

      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));

      try {
        await _saveCurrent();
      } catch (_) {
        // Preserve the original generation error.
      }
    }

    if (mounted) _scrollToBottom();
  }

  void _openImageViewer(String path) {
    if (!File(path).existsSync()) return;

    showDialog<void>(
      context: context,
      barrierColor: Colors.black,
      builder: (dialogContext) => Dialog(
        backgroundColor: Colors.black,
        insetPadding: EdgeInsets.zero,
        child: SafeArea(
          child: Stack(
            children: [
              Positioned.fill(
                child: InteractiveViewer(
                  minScale: 0.5,
                  maxScale: 5,
                  child: Center(
                    child: Image.file(
                      File(path),
                      fit: BoxFit.contain,
                      errorBuilder: (_, _, _) => const Text(
                        'Image unavailable',
                        style: TextStyle(color: Colors.white),
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                top: 8,
                right: 8,
                child: IconButton(
                  tooltip: 'Close image',
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  icon: const Icon(
                    Icons.close_rounded,
                    color: Colors.white,
                    size: 28,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> send({int? retryMessageIndex}) async {
    if (sending) return;

    final retrying = retryMessageIndex != null;

    if (retrying &&
        (retryMessageIndex < 0 ||
            retryMessageIndex >= messages.length ||
            messages[retryMessageIndex].role != 'user' ||
            _retryMessageIndex != retryMessageIndex)) {
      return;
    }

    final retryAssistantIndex = retrying ? _retryAssistantIndex : null;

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

    final text = retrying
        ? messages[retryMessageIndex].content
        : controller.text.trim();

    if (!retrying && text.isEmpty && _pendingAttachments.isEmpty) {
      return;
    }

    final visionAttachments = <_PickedAttachment>[];

    final analysisAttachments = <_PickedAttachment>[];

    // New attachments are analysed once. On retry, restore the original
    // supported files from the metadata saved with the failed user message.
    if (!retrying && _pendingAttachments.isNotEmpty) {
      for (final attachment in _pendingAttachments) {
        final extension =
            (attachment.extension ??
                    (attachment.name.contains('.')
                        ? attachment.name.split('.').last
                        : ''))
                .toLowerCase();

        // JPEG, PNG and WebP remain exclusively in the vision pipeline.
        if (!{'jpg', 'jpeg', 'png', 'webp'}.contains(extension)) {
          analysisAttachments.add(attachment);
        }
      }
    } else if (retrying) {
      final failedMessage = messages[retryMessageIndex];

      for (final metadata in failedMessage.attachments) {
        final extension = (metadata['extension'] ?? '').toLowerCase();

        final requiresExtraction =
            ImageAttachmentExtractor.supportedExtensions.contains(extension) &&
                !{'jpg', 'jpeg', 'png', 'webp'}.contains(extension) ||
            AttachmentAnalysisService.isSupportedTextExtension(extension) ||
            OfficeAttachmentExtractor.isSupportedExtension(extension);

        if (!requiresExtraction) continue;

        final path = metadata['path'];
        if (path == null || path.isEmpty) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'The original attachment ${metadata['name'] ?? ''} is unavailable. Please attach it again.',
              ),
            ),
          );
          return;
        }

        final file = File(path);
        if (!await file.exists()) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'The original attachment ${metadata['name'] ?? ''} is missing. Please attach it again.',
              ),
            ),
          );
          return;
        }

        final length = await file.length();
        if (length <= 0) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'The original attachment ${metadata['name'] ?? ''} is empty.',
              ),
            ),
          );
          return;
        }

        analysisAttachments.add(
          _PickedAttachment.restored(
            name: metadata['name'] ?? 'attachment.$extension',
            size: length,
            extension: extension,
            previewBytes: null,
            sourcePath: path,
          ),
        );
      }
    }

    if (!retrying && _pendingAttachments.isNotEmpty) {
      const visionImageExtensions = {'jpg', 'jpeg', 'png', 'webp'};

      for (final attachment in _pendingAttachments) {
        final extension =
            (attachment.extension ??
                    (attachment.name.contains('.')
                        ? attachment.name.split('.').last
                        : ''))
                .toLowerCase();

        final length = await attachment.getLength();

        if (length <= 0) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('${attachment.name} is empty.')),
          );
          return;
        }

        // Only supported image formats enter the existing vision pipeline.
        // Other files remain valid attachments and are stored normally.
        if (visionImageExtensions.contains(extension)) {
          visionAttachments.add(attachment);
        }
      }
    }

    final editingIndex = _editingMessageIndex;

    if (editingIndex != null &&
        (editingIndex < 0 || editingIndex >= messages.length)) {
      _cancelEditMessage();
      return;
    }

    const supportedImageExtensions = {'jpg', 'jpeg', 'png', 'webp'};

    _ChatMessage? imageContextMessage;

    if (editingIndex != null) {
      final editedMessage = messages[editingIndex];

      final editedMessageHasImage = editedMessage.attachments.any(
        (attachment) => supportedImageExtensions.contains(
          (attachment['extension'] ?? '').toLowerCase(),
        ),
      );

      if (editedMessageHasImage) {
        imageContextMessage = editedMessage;
      } else {
        // Editing a text-only follow-up must retain its earlier image context.
        for (var index = editingIndex - 1; index >= 0; index--) {
          final candidate = messages[index];

          if (candidate.role != 'user') continue;

          final containsSupportedImage = candidate.attachments.any(
            (attachment) => supportedImageExtensions.contains(
              (attachment['extension'] ?? '').toLowerCase(),
            ),
          );

          if (containsSupportedImage) {
            imageContextMessage = candidate;
            break;
          }
        }
      }
    } else if (retrying) {
      final failedMessage = messages[retryMessageIndex];

      final failedMessageHasImage = failedMessage.attachments.any(
        (attachment) => supportedImageExtensions.contains(
          (attachment['extension'] ?? '').toLowerCase(),
        ),
      );

      if (failedMessageHasImage) {
        imageContextMessage = failedMessage;
      } else {
        for (var index = retryMessageIndex - 1; index >= 0; index--) {
          final candidate = messages[index];

          if (candidate.role != 'user') continue;

          final containsSupportedImage = candidate.attachments.any(
            (attachment) => supportedImageExtensions.contains(
              (attachment['extension'] ?? '').toLowerCase(),
            ),
          );

          if (containsSupportedImage) {
            imageContextMessage = candidate;
            break;
          }
        }
      }
    } else if (_pendingAttachments.isEmpty) {
      // Reuse the latest earlier user image for text-only follow-up questions.
      for (final message in messages.reversed) {
        if (message.imagePath != null && message.imagePath!.isNotEmpty) {
          imageContextMessage = message;
          break;
        }

        if (message.role != 'user') continue;

        final containsSupportedImage = message.attachments.any(
          (attachment) => supportedImageExtensions.contains(
            (attachment['extension'] ?? '').toLowerCase(),
          ),
        );

        if (containsSupportedImage) {
          imageContextMessage = message;
          break;
        }
      }
    }

    if (imageContextMessage != null) {
      final originalMessage = imageContextMessage;

      if (originalMessage.imagePath != null &&
          originalMessage.imagePath!.isNotEmpty) {
        final generatedFile = File(originalMessage.imagePath!);

        try {
          if (!await generatedFile.exists()) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'The previously generated image is no longer available.',
                ),
              ),
            );
            return;
          }

          final length = await generatedFile.length();

          if (length <= 0) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('The previous generated image is empty.'),
              ),
            );
            return;
          }

          visionAttachments.add(
            _PickedAttachment.restored(
              name: 'tiva_generated_image.jpg',
              size: length,
              extension: 'jpg',
              previewBytes: null,
              sourcePath: generatedFile.path,
            ),
          );
        } catch (_) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'TIVA could not read the previous generated image.',
              ),
            ),
          );
          return;
        }
      }

      for (final attachment in originalMessage.attachments) {
        final extension = (attachment['extension'] ?? '').toLowerCase();

        if (!supportedImageExtensions.contains(extension)) {
          continue;
        }

        final path = attachment['path'];

        if (path == null || path.isEmpty) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'This image is no longer available. Please send it again.',
              ),
            ),
          );
          return;
        }

        final imageFile = File(path);

        try {
          if (!await imageFile.exists()) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'This image file is missing. Please send it again.',
                ),
              ),
            );
            return;
          }

          final length = await imageFile.length();

          if (length <= 0) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('The original image is empty.')),
            );
            return;
          }

          final name = attachment['name'] ?? 'image.$extension';

          visionAttachments.add(
            _PickedAttachment.restored(
              name: name,
              size: length,
              extension: extension,
              previewBytes: null,
              sourcePath: imageFile.path,
            ),
          );
        } catch (_) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'TIVA could not read this saved image. Please attach it again.',
              ),
            ),
          );
          return;
        }
      }
    }

    if (editingIndex != null && _pendingAttachments.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Remove attachments before editing a message.'),
        ),
      );
      return;
    }

    const generationImageExtensions = {'jpg', 'jpeg', 'png', 'webp'};

    final generationAttachments = _pendingAttachments.isNotEmpty
        ? _pendingAttachments
        : visionAttachments;

    final generationReferencesSupported = generationAttachments.every((item) {
      final extension =
          (item.extension ??
                  (item.name.contains('.') ? item.name.split('.').last : ''))
              .toLowerCase();
      return generationImageExtensions.contains(extension);
    });

    final generationReferenceMetadata =
        _pendingAttachments.isNotEmpty || imageContextMessage == null
        ? const <Map<String, String>>[]
        : imageContextMessage.imagePath != null
        ? [
            {
              'name': 'tiva_generated_image.jpg',
              'extension': 'jpg',
              'path': imageContextMessage.imagePath!,
            },
          ]
        : imageContextMessage.attachments
              .where(
                (attachment) => generationImageExtensions.contains(
                  (attachment['extension'] ?? '').toLowerCase(),
                ),
              )
              .map((attachment) => Map<String, String>.from(attachment))
              .toList();

    if (!retrying &&
        editingIndex == null &&
        text.isNotEmpty &&
        generationReferencesSupported &&
        generationAttachments.length <= 4 &&
        _isImageGenerationPrompt(
          text,
          hasReferences: generationAttachments.isNotEmpty,
        )) {
      await _generateImageFromPrompt(
        text,
        referenceAttachments:
            _pendingAttachments.isEmpty && generationAttachments.isNotEmpty
            ? generationAttachments
            : null,
        existingReferenceMetadata: generationReferenceMetadata,
      );
      return;
    }

    final attachmentMetadata = <Map<String, String>>[];

    if (!retrying && _pendingAttachments.isNotEmpty) {
      try {
        final appDirectory = await getApplicationDocumentsDirectory();
        final attachmentDirectory = Directory(
          '${appDirectory.path}/chat_attachments',
        );
        await attachmentDirectory.create(recursive: true);

        for (var index = 0; index < _pendingAttachments.length; index++) {
          final item = _pendingAttachments[index];
          final name = item.name;
          final extension =
              (item.extension ??
                      (name.contains('.') ? name.split('.').last : ''))
                  .toLowerCase();

          final sourcePath = item.sourcePath;

          final safeName = name.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');

          final storedFile = File(
            '${attachmentDirectory.path}/'
            '${DateTime.now().microsecondsSinceEpoch}_${index}_$safeName',
          );

          if (sourcePath != null) {
            await File(sourcePath).copy(storedFile.path);
          } else {
            final originalBytes = await item.readOriginalBytes();
            if (originalBytes.isEmpty) {
              throw Exception('Invalid empty attachment: $name');
            }
            await storedFile.writeAsBytes(originalBytes, flush: true);
          }

          attachmentMetadata.add({
            'name': name,
            'extension': extension,
            'path': storedFile.path,
          });
        }
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'TIVA could not save the selected attachment. Please try again.',
              ),
            ),
          );
        }
        return;
      }
    }

    if (!retrying) controller.clear();

    String? localWarning;
    int? requestMessageIndex;

    // Editing an existing message must not trigger another memory prompt.
    if (!retrying && editingIndex == null && text.isNotEmpty) {
      try {
        await _confirmMemory(text);
      } catch (_) {
        localWarning = 'Your message can still be sent, but the memory note could not be saved.';
      }
    }

    if (!mounted) return;

    setState(() {
      if (messages.isEmpty && conversationTitle == 'New conversation') {
        final clean = text.replaceAll(RegExp(r'\s+'), ' ').trim();
        conversationTitle = clean.isEmpty
            ? 'Image conversation'
            : clean.length > 30
            ? '${clean.substring(0, 30)}…'
            : clean;
      }

      if (retrying) {
        requestMessageIndex = retryMessageIndex;
      } else if (editingIndex != null) {
        requestMessageIndex = editingIndex;
        final originalMessage = messages[editingIndex];
        final originalSentAt = originalMessage.sentAt ?? DateTime.now();
        messages[editingIndex] = _ChatMessage(
          'user',
          text,
          attachments: originalMessage.attachments,
          sentAt: originalSentAt,
          imagePath: originalMessage.imagePath,
        );
        messages.removeRange(editingIndex + 1, messages.length);
        _editingMessageIndex = null;
      } else {
        requestMessageIndex = messages.length;
        messages.add(
          _ChatMessage(
            'user',
            text,
            attachments: attachmentMetadata,
            sentAt: DateTime.now(),
          ),
        );
      }

      sending = true;
      error = localWarning;

      if (!retrying) {
        _retryMessageIndex = null;
        _retryAssistantIndex = null;
        _offlineMessageIndex = null;
      }
    });

    _scrollToBottom();

    int? responseMessageIndex = retrying ? retryAssistantIndex : null;

    try {
      // Saving locally is attempted, but must not prevent the AI request.
      try {
        await _saveCurrent();
      } catch (_) {
        localWarning = 'Your message was sent, but its conversation could not be saved locally.';
      }

      final requestMessages = retrying
          ? messages.take(retryMessageIndex + 1)
          : messages;

      final payload = requestMessages
          .map((m) => {'role': m.role, 'content': m.content})
          .toList();

      final savedMemories = await store.loadMemories();

      var reply = '';

      if (visionAttachments.isNotEmpty || analysisAttachments.isNotEmpty) {
        final imageReplies = <String>[];
        final visionPrompt = text.isEmpty
            ? 'Describe this image and its important details.'
            : text;

        for (var index = 0; index < visionAttachments.length; index++) {
          final attachment = visionAttachments[index];
          final extension =
              (attachment.extension ??
                      (attachment.name.contains('.')
                          ? attachment.name.split('.').last
                          : ''))
                  .toLowerCase();

          const imageMimeTypes = {
            'jpg': 'image/jpeg',
            'jpeg': 'image/jpeg',
            'png': 'image/png',
            'webp': 'image/webp',
          };

          final originalLength = await attachment.getLength();

          if (originalLength <= 0) {
            throw AiServiceException(
              '${attachment.name} is empty.',
              showOriginalMessage: true,
            );
          }

          late Uint8List imageBytes;
          var mimeType = imageMimeTypes[extension]!;

          if (originalLength > 5 * 1024 * 1024) {
            imageBytes = await _resizeReferenceImage(
              sourcePath: attachment.sourcePath,
              bytes: attachment.sourcePath == null
                  ? await attachment.readOriginalBytes()
                  : null,
              maxBytes: 5 * 1024 * 1024,
              maxDimension: 1024,
            );
            mimeType = 'image/png';
          } else {
            imageBytes = await attachment.readOriginalBytes();
          }

          if (imageBytes.isEmpty || imageBytes.length > 5 * 1024 * 1024) {
            throw AiServiceException(
              'The prepared image could not meet the vision analysis limit.',
              showOriginalMessage: true,
            );
          }

          final imageReply = await service.analyzeImage(
            imageBytes: imageBytes,
            mimeType: mimeType,
            prompt: visionAttachments.length == 1
                ? visionPrompt
                : '$visionPrompt\n\n'
                      'This is image ${index + 1} of '
                      '${visionAttachments.length}. Analyse this image '
                      'as part of the complete image collection.',
            mode: mode,
          );

          imageReplies.add(
            visionAttachments.length == 1
                ? imageReply
                : 'Image ${index + 1}:\n$imageReply',
          );
        }

        for (final attachment in analysisAttachments) {
          final extension =
              (attachment.extension ??
                      (attachment.name.contains('.')
                          ? attachment.name.split('.').last
                          : ''))
                  .toLowerCase();

          final bytes = await attachment.readOriginalBytes();
          if (bytes.isEmpty) {
            throw AiServiceException(
              '${attachment.name} is empty.',
              showOriginalMessage: true,
            );
          }

          final prompt = text.isEmpty
              ? 'Analyse this attachment and explain its important content.'
              : text;

          if (ImageAttachmentExtractor.supportedExtensions.contains(
                extension,
              ) &&
              !{'jpg', 'jpeg', 'png', 'webp'}.contains(extension)) {
            final frames = await ImageAttachmentExtractor.extractImageFrames(
              name: attachment.name,
              bytes: bytes,
            );

            for (final frame in frames) {
              final result = await service.analyzeImage(
                imageBytes: frame.bytes,
                mimeType: frame.mimeType,
                prompt: frames.length == 1
                    ? prompt
                    : '$prompt\n\nThis is frame ${frame.frameIndex + 1} '
                          'of ${frame.totalFrames} from ${attachment.name}.',
                mode: mode,
              );

              imageReplies.add(
                '${attachment.name} — frame ${frame.frameIndex + 1}:\n$result',
              );
            }
          } else if (AttachmentAnalysisService.isSupportedTextExtension(
            extension,
          )) {
            final extracted = await AttachmentAnalysisService.extractText(
              name: attachment.name,
              bytes: bytes,
            );

            final result = await service.analyzeFile(
              name: extracted.name,
              mimeType: extracted.mimeType,
              content: extracted.content,
              prompt: prompt,
              mode: mode,
            );

            imageReplies.add(
              '${attachment.name}:\n$result'
              '${extracted.wasTruncated ? '\n\n[The extracted text was shortened to fit the analysis limit.]' : ''}',
            );
          } else if (OfficeAttachmentExtractor.isSupportedExtension(
            extension,
          )) {
            final extracted = await OfficeAttachmentExtractor.extract(
              name: attachment.name,
              bytes: bytes,
            );

            final result = await service.analyzeFile(
              name: extracted.name,
              mimeType: extracted.mimeType,
              content: extracted.content,
              prompt: prompt,
              mode: mode,
            );

            imageReplies.add(
              '${attachment.name}:\n$result'
              '${extracted.wasTruncated ? '\n\n[The extracted document content was shortened to fit the analysis limit.]' : ''}',
            );
          } else {
            throw AiServiceException(
              'TIVA does not support analysing ${attachment.name}. '
              'Please attach a supported image, text file or Office document.',
              showOriginalMessage: true,
            );
          }
        }

        reply = imageReplies.join('\n\n');

        if (!mounted) return;

        setState(() {
          final existingIndex = responseMessageIndex;

          if (existingIndex != null &&
              existingIndex >= 0 &&
              existingIndex < messages.length &&
              messages[existingIndex].role == 'assistant') {
            messages[existingIndex] = _ChatMessage('assistant', reply);
          } else if (retrying) {
            final insertAt = (retryMessageIndex + 1)
                .clamp(0, messages.length)
                .toInt();
            responseMessageIndex = insertAt;
            messages.insert(insertAt, _ChatMessage('assistant', reply));
          } else {
            responseMessageIndex = messages.length;
            messages.add(_ChatMessage('assistant', reply));
          }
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
            final existingIndex = responseMessageIndex;

            if (existingIndex != null &&
                existingIndex >= 0 &&
                existingIndex < messages.length &&
                messages[existingIndex].role == 'assistant') {
              messages[existingIndex] = _ChatMessage('assistant', reply);
            } else if (retrying) {
              final insertAt = (retryMessageIndex + 1)
                  .clamp(0, messages.length)
                  .toInt();
              responseMessageIndex = insertAt;
              messages.insert(insertAt, _ChatMessage('assistant', reply));
            } else {
              responseMessageIndex = messages.length;
              messages.add(_ChatMessage('assistant', reply));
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

        if (!retrying) {
          _pendingAttachments.clear();
        }

        _retryMessageIndex = null;
        _retryAssistantIndex = null;
        _offlineMessageIndex = null;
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
              'TIVA replied, but the conversation could not be saved locally.',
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
                'TIVA could not read the response aloud. Please try again.',
              ].whereType<String>().join(' ');
            });
          }
        }
      }
    } catch (e) {
      if (!mounted) return;

      final serviceError = e is AiServiceException ? e : null;

      final partialResponseIndex = responseMessageIndex;
      final partialResponsePreserved =
          partialResponseIndex != null &&
          partialResponseIndex >= 0 &&
          partialResponseIndex < messages.length &&
          messages[partialResponseIndex].role == 'assistant' &&
          messages[partialResponseIndex].content.trim().isNotEmpty;

      setState(() {
        sending = false;
        _retryMessageIndex = requestMessageIndex;
        _retryAssistantIndex = responseMessageIndex;
        _offlineMessageIndex = serviceError?.isOffline == true
            ? requestMessageIndex
            : null;

        if (serviceError?.isOffline == true) {
          error = null;
        } else if (serviceError != null &&
            !serviceError.showOriginalMessage) {
          error = null;
        } else {
          final message =
              serviceError?.message ??
              'Could not complete the request. Check the connection and try again.';

          error = partialResponsePreserved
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
                ..addAll(
                  updatedMessages.asMap().entries.map((entry) {
                    final m = entry.value;
                    final role = m['role'] ?? '';
                    final previous = entry.key < previousMessages.length
                        ? previousMessages[entry.key]
                        : null;
                    return _ChatMessage(
                      role,
                      m['content'] ?? '',
                      sentAt: previous != null && previous.role == role
                          ? previous.sentAt
                          : DateTime.now(),
                    );
                  }),
                );

              if (conversationTitle == 'New conversation' &&
                  messages.isNotEmpty) {
                final firstUser = messages
                    .firstWhere(
                      (m) => m.role == 'user',
                      orElse: () => const _ChatMessage('', ''),
                    )
                    .content;

                if (firstUser.isNotEmpty) {
                  final clean = firstUser
                      .replaceAll(RegExp(r'\s+'), ' ')
                      .trim();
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
      _retryMessageIndex = null;
      _retryAssistantIndex = null;
      _offlineMessageIndex = null;
      controller.clear();
      messages.clear();
      _pendingAttachments.clear();
      error = null;
    });
    _scrollToBottom();
  }

  Future<void> _openConversation(Map<String, dynamic> item) async {
    if (sending) return;
    setState(() {
      _applyConversation(item);
      error = null;
    });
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
          final value = await _askRename(
            sheetContext,
            item['title'] as String? ?? 'New conversation',
          );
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
              content: Text(
                '“${item['title']}” will be removed from this device.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, false),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(dialogContext, true),
                  child: const Text('Delete'),
                ),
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
        content: TextField(
          controller: edit,
          autofocus: true,
          maxLength: 50,
          decoration: const InputDecoration(hintText: 'Conversation name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, edit.text),
            child: const Text('Save'),
          ),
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
      if (!mounted || generation != _dictationGeneration || !_dictationActive) {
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
    if (!_dictationActive || generation != _dictationGeneration || !mounted) {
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
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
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
                    const Icon(
                      Icons.schedule_rounded,
                      size: 17,
                      color: TivaColors.cyan,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      _formatMessageSentDate(message.sentAt),
                      style: const TextStyle(
                        color: TivaColors.muted,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              if (_retryMessageIndex == index)
                ListTile(
                  leading: const Icon(Icons.refresh_rounded),
                  title: const Text('Retry'),
                  enabled: !sending,
                  onTap: sending
                      ? null
                      : () => Navigator.pop(sheetContext, 'retry'),
                ),
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: const Text('Edit'),
                enabled: !sending && message.attachments.isEmpty,
                onTap: sending || message.attachments.isNotEmpty
                    ? null
                    : () => Navigator.pop(sheetContext, 'edit'),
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
      case 'retry':
        await send(retryMessageIndex: index);
        break;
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

  Future<void> _copyText(
    String text, {
    String label = 'Copied to clipboard',
  }) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.check_circle_rounded,
              size: 16,
              color: Color(0xFFB7FF35),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFFF4F7F3),
                ),
              ),
            ),
          ],
        ),
        behavior: SnackBarBehavior.floating,
        width: 225,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        backgroundColor: const Color(0xFF18251D),
        elevation: 5,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: BorderSide(
            color: const Color(0xFFB7FF35).withValues(alpha: 0.20),
          ),
        ),
        duration: const Duration(milliseconds: 1400),
      ),
    );
  }

  Future<void> _copyConversation() async {
    if (messages.isEmpty) return;

    final transcript = messages
        .map((message) {
          final speaker = message.role == 'user' ? 'You' : 'TIVA';
          return '$speaker:\n${message.content}';
        })
        .join('\n\n');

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
        setState(() => error = 'TIVA could not read the response aloud. Please try again.');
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
            setState(() => error = 'TIVA could not read the response aloud. Please try again.');
          }
        }
        return;
      }
    }
  }

  Future<void> clearCurrentConversation() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: TivaColors.surface,
        title: const Text('Clear this conversation?'),
        content: const Text(
          'This conversation will be deleted from this device.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (yes == true) {
      await store.deleteConversation(conversationId);
      await _newConversation();
      await _refreshConversations();
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (scrollController.hasClients) {
        scrollController.animateTo(
          scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> pickAttachments() async {
    await _pickAttachments();
  }

  Future<void> _pickAttachments() async {
    if (sending || _editingMessageIndex != null) return;

    try {
      final selected = await FilePicker.pickFiles(
        type: FileType.any,
        dialogTitle: 'Select files for TIVA',
      );

      if (!mounted || selected.isEmpty) return;

      final additions = <_PickedAttachment>[];

      for (final file in selected) {
        // Keep the original file as the attachment source.
        // Do not load the complete image merely to display its preview.
        additions.add(_PickedAttachment(file: file));
      }

      if (!mounted) return;

      setState(() => _pendingAttachments.addAll(additions));
    } catch (e) {
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not open or read the selected files.'),
        ),
      );
    }
  }

  Future<void> _pickImageFromCamera() async {
    if (sending || _editingMessageIndex != null) return;

    try {
      final image = await ImagePicker().pickImage(
        source: ImageSource.camera,
        imageQuality: 90,
      );

      if (!mounted || image == null) return;

      await _addPickedImages([image], fallbackExtension: 'jpg');
    } catch (e) {
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not open the camera or attach the photo.'),
        ),
      );
    }
  }

  Future<void> _pickImagesFromPhotos() async {
    if (sending || _editingMessageIndex != null) return;

    try {
      final images = await ImagePicker().pickMultiImage(
        imageQuality: 90,
      );

      if (!mounted || images.isEmpty) return;

      await _addPickedImages(images);
    } catch (e) {
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not open or read the selected photos.'),
        ),
      );
    }
  }

  Future<void> _addPickedImages(
    List<XFile> images, {
    String? fallbackExtension,
  }) async {
    final additions = <_PickedAttachment>[];

    for (final image in images) {
      final name = image.name.trim();
      final pathName = image.path.split(RegExp(r'[/\\\\]')).last;
      final sourceName = name.isNotEmpty ? name : pathName;

      var extension = sourceName.contains('.')
          ? sourceName.split('.').last.toLowerCase()
          : null;

      if (extension == null || extension.isEmpty) {
        extension = fallbackExtension;
      }

      final safeExtension = extension == null || extension.isEmpty
          ? null
          : extension;

      final attachmentName = sourceName.contains('.')
          ? sourceName
          : safeExtension == null
          ? sourceName
          : 'tiva_image_${DateTime.now().microsecondsSinceEpoch}.$safeExtension';

      additions.add(
        _PickedAttachment.restored(
          name: attachmentName,
          size: await image.length(),
          extension: safeExtension,
          previewBytes: null,
          sourcePath: image.path,
        ),
      );
    }

    if (!mounted || additions.isEmpty) return;

    setState(() => _pendingAttachments.addAll(additions));
  }

  void _removeAttachment(int index) {
    if (index < 0 || index >= _pendingAttachments.length) return;
    setState(() => _pendingAttachments.removeAt(index));
  }

  Widget _buildOfflineRetryNotice(int index) {
    return Container(
      margin: const EdgeInsets.only(top: 9, bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      constraints: const BoxConstraints(maxWidth: 310),
      decoration: BoxDecoration(
        color: const Color(0xFF101810),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: TivaColors.mint.withValues(alpha: 0.30),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SvgPicture.asset(
            'assets/icon/wifi_off.svg',
            width: 23,
            height: 23,
          ),
          const SizedBox(width: 9),
          Flexible(
            child: Text(
              "You're offline. Check your internet connection.",
              style: const TextStyle(
                color: TivaColors.text,
                fontSize: 11,
                height: 1.35,
              ),
            ),
          ),
          const SizedBox(width: 5),
          TextButton(
            onPressed: sending
                ? null
                : () => send(retryMessageIndex: index),
            style: TextButton.styleFrom(
              foregroundColor: TivaColors.mint,
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 6),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text(
              'Retry',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAttachmentTray() {
    if (_pendingAttachments.isEmpty) {
      return const SizedBox.shrink();
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 7, 14, 3),
      child: SizedBox(
        height: 72,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: _pendingAttachments.length,
          separatorBuilder: (_, __) => const SizedBox(width: 9),
          itemBuilder: (context, index) {
            final item = _pendingAttachments[index];
            final extension =
                (item.extension ??
                        (item.name.contains('.')
                            ? item.name.split('.').last
                            : ''))
                    .toLowerCase();
            const imageExtensions = {
              'jpg',
              'jpeg',
              'png',
              'gif',
              'webp',
              'bmp',
            };
            final isImage = imageExtensions.contains(extension);
            final imagePath = item.sourcePath;

            final previewIcon =
                {
                  'mp4': Icons.movie_outlined,
                  'mov': Icons.movie_outlined,
                  'mkv': Icons.movie_outlined,
                  'webm': Icons.movie_outlined,
                  'avi': Icons.movie_outlined,
                  'pdf': Icons.picture_as_pdf_outlined,
                  'doc': Icons.description_outlined,
                  'docx': Icons.description_outlined,
                  'txt': Icons.description_outlined,
                  'rtf': Icons.description_outlined,
                  'xls': Icons.table_chart_outlined,
                  'xlsx': Icons.table_chart_outlined,
                  'csv': Icons.table_chart_outlined,
                  'ppt': Icons.slideshow_outlined,
                  'pptx': Icons.slideshow_outlined,
                }[extension] ??
                Icons.insert_drive_file_outlined;

            return SizedBox(
              width: 66,
              height: 66,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned.fill(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: isImage && item.previewBytes != null
                          ? Image.memory(
                              item.previewBytes!,
                              fit: BoxFit.cover,
                              cacheWidth: 132,
                              cacheHeight: 132,
                              errorBuilder: (_, __, ___) => Container(
                                color: TivaColors.cyan.withValues(alpha: .10),
                                child: const Icon(
                                  Icons.broken_image_outlined,
                                  color: TivaColors.cyan,
                                ),
                              ),
                            )
                          : isImage && imagePath != null
                          ? Image.file(
                              File(imagePath),
                              fit: BoxFit.cover,
                              cacheWidth: 132,
                              cacheHeight: 132,
                              errorBuilder: (_, __, ___) => Container(
                                color: TivaColors.cyan.withValues(alpha: .10),
                                child: const Icon(
                                  Icons.broken_image_outlined,
                                  color: TivaColors.cyan,
                                ),
                              ),
                            )
                          : Container(
                              decoration: BoxDecoration(
                                color: const Color(0xFF202020),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: TivaColors.cyan.withValues(alpha: .25),
                                ),
                              ),
                              child: Icon(
                                previewIcon,
                                color: TivaColors.cyan,
                                size: 26,
                              ),
                            ),
                    ),
                  ),
                  Positioned(
                    right: -5,
                    top: -5,
                    child: Material(
                      color: Colors.black.withValues(alpha: .85),
                      shape: const CircleBorder(),
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: () => _removeAttachment(index),
                        child: const Padding(
                          padding: EdgeInsets.all(4),
                          child: Icon(
                            Icons.close_rounded,
                            size: 14,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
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
                style: const TextStyle(color: TivaColors.text, fontSize: 13),
                items: const [
                  DropdownMenuItem(
                    value: 'companion',
                    child: Text('Companion'),
                  ),
                  DropdownMenuItem(value: 'jokes', child: Text('Jokes & Fun')),
                  DropdownMenuItem(value: 'coding', child: Text('Coding')),
                  DropdownMenuItem(value: 'research', child: Text('Research')),
                ],
                onChanged: sending
                    ? null
                    : (value) => setState(() => mode = value ?? 'companion'),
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
                  child: CircularProgressIndicator(color: TivaColors.cyan),
                )
              : messages.isEmpty
              ? _emptyState()
              : ListView.builder(
                  controller: scrollController,
                  padding: const EdgeInsets.fromLTRB(17, 15, 17, 22),
                  itemCount:
                      messages.length +
                      (sending &&
                              (messages.isEmpty ||
                                  messages.last.role != 'assistant')
                          ? 1
                          : 0),
                  itemBuilder: (context, index) {
                    if (index == messages.length) {
                      return const _ThinkingIndicator();
                    }

                    final message = messages[index];
                    final isUser = message.role == 'user';

                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: isUser
                          ? CrossAxisAlignment.end
                          : CrossAxisAlignment.start,
                      children: [
                        _Bubble(
                          isUser: isUser,
                      text: message.content,
                      attachments: message.attachments,
                      imagePath: message.imagePath,
                      isGeneratingImage: message.isGeneratingImage,
                      onOpenImage: _openImageViewer,
                      onShare: message.imagePath == null
                          ? null
                          : () async {
                              try {
                                await SharePlus.instance.share(
                                  ShareParams(
                                    files: [
                                      XFile(
                                        message.imagePath!,
                                        mimeType: 'image/jpeg',
                                      ),
                                    ],
                                    text: 'Created with TIVA AI',
                                    title: 'Share TIVA image',
                                  ),
                                );
                              } catch (_) {
                                if (mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text(
                                        'Could not share this image.',
                                      ),
                                    ),
                                  );
                                }
                              }
                            },
                      onLongPress: isUser
                          ? () => _showUserMessageActions(index)
                          : null,
                      selectable: _selectedMessageIndex == index,
                      onCopy: isUser ? null : () => _copyText(message.content),
                      onSpeak: isUser
                          ? null
                          : () => _toggleResponseSpeech(index, message.content),
                      isSpeaking: !isUser && _speakingMessageIndex == index,
                          onCopyCode: isUser
                              ? null
                              : (code) => _copyText(code, label: 'Code copied'),
                        ),
                        if (isUser && _offlineMessageIndex == index)
                          _buildOfflineRetryNotice(index),
                      ],
                    );
                  },
                ),
        ),

        if (_retryMessageIndex != null &&
            _offlineMessageIndex != _retryMessageIndex)
          Container(
            margin: const EdgeInsets.fromLTRB(14, 5, 14, 7),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: TivaColors.cyan.withValues(alpha: .08),
              borderRadius: BorderRadius.circular(13),
              border: Border.all(color: TivaColors.cyan.withValues(alpha: .25)),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.wifi_off_rounded,
                  color: TivaColors.cyan,
                  size: 19,
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    error ??
                        'TIVA could not complete this response. You can retry.',
                    style: const TextStyle(
                      color: TivaColors.text,
                      fontSize: 11,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                TextButton.icon(
                  onPressed: sending
                      ? null
                      : () => send(retryMessageIndex: _retryMessageIndex!),
                  icon: const Icon(Icons.refresh_rounded, size: 16),
                  label: const Text('Retry'),
                ),
              ],
            ),
          ),

        if (_editingMessageIndex != null)
          Container(
            margin: const EdgeInsets.fromLTRB(14, 5, 14, 2),
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
            decoration: BoxDecoration(
              color: TivaColors.cyan.withValues(alpha: .09),
              borderRadius: BorderRadius.circular(13),
              border: Border.all(color: TivaColors.cyan.withValues(alpha: .25)),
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
              border: Border.all(color: Colors.white.withValues(alpha: .10)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    PopupMenuButton<String>(
                      tooltip: 'Add attachment',
                      enabled: !sending && _editingMessageIndex == null,
                      icon: const Icon(
                        Icons.add_rounded,
                        color: TivaColors.text,
                      ),
                      color: const Color(0xFF101A13),
                      surfaceTintColor: Colors.transparent,
                      elevation: 12,
                      offset: const Offset(0, -8),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                        side: BorderSide(
                          color: const Color(0xFFB7FF35)
                              .withValues(alpha: 0.17),
                        ),
                      ),
                      onSelected: (value) {
                        switch (value) {
                          case 'camera':
                            _pickImageFromCamera();
                            break;
                          case 'photos':
                            _pickImagesFromPhotos();
                            break;
                          case 'files':
                            _pickAttachments();
                            break;
                        }
                      },
                      itemBuilder: (context) => [
                        _attachmentMenuItem(
                          'camera',
                          'Camera',
                          'assets/icon/attachment_camera.svg',
                        ),
                        _attachmentMenuItem(
                          'photos',
                          'Photos',
                          'assets/icon/attachment_photos.svg',
                        ),
                        _attachmentMenuItem(
                          'files',
                          'Files',
                          'assets/icon/attachment_files.svg',
                        ),
                      ],
                    ),
                    Expanded(
                      child: TextField(
                        controller: controller,
                        minLines: 1,
                        maxLines: 5,
                        textInputAction: TextInputAction.newline,
                        decoration: InputDecoration(
                          hintText: listening ? 'Listening…' : 'Message TIVA',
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
                        listening ? Icons.mic_rounded : Icons.mic_none_rounded,
                        color: listening ? TivaColors.pink : TivaColors.muted,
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
          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 15),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: Colors.white.withValues(alpha: .09)),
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
                child: Icon(icon, size: 22, color: TivaColors.mint),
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
  final String? imagePath;
  final bool isGeneratingImage;
  final VoidCallback? onShare;
  final VoidCallback? onLongPress;
  final bool selectable;
  final VoidCallback? onCopy;
  final VoidCallback? onSpeak;
  final bool isSpeaking;
  final ValueChanged<String>? onCopyCode;
  final ValueChanged<String>? onOpenImage;

  const _Bubble({
    required this.isUser,
    required this.text,
    this.attachments = const [],
    this.imagePath,
    this.isGeneratingImage = false,
    this.onShare,
    this.onLongPress,
    this.selectable = false,
    this.onCopy,
    this.onSpeak,
    this.isSpeaking = false,
    this.onCopyCode,
    this.onOpenImage,
  });

  Widget _buildAttachment(
    BuildContext context,
    Map<String, String> attachment,
  ) {
    final path = attachment['path'];
    final extension = (attachment['extension'] ?? '').toLowerCase();
    const imageExtensions = {'jpg', 'jpeg', 'png', 'webp', 'gif', 'bmp'};

    final attachmentIcon =
        {
          'mp4': Icons.movie_outlined,
          'mov': Icons.movie_outlined,
          'mkv': Icons.movie_outlined,
          'webm': Icons.movie_outlined,
          'avi': Icons.movie_outlined,
          'pdf': Icons.picture_as_pdf_outlined,
          'doc': Icons.description_outlined,
          'docx': Icons.description_outlined,
          'txt': Icons.description_outlined,
          'rtf': Icons.description_outlined,
          'xls': Icons.table_chart_outlined,
          'xlsx': Icons.table_chart_outlined,
          'csv': Icons.table_chart_outlined,
          'ppt': Icons.slideshow_outlined,
          'pptx': Icons.slideshow_outlined,
        }[extension] ??
        Icons.insert_drive_file_outlined;

    if (path != null &&
        path.isNotEmpty &&
        imageExtensions.contains(extension) &&
        File(path).existsSync()) {
      return GestureDetector(
        onTap: onOpenImage == null ? null : () => onOpenImage!(path),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(13),
          child: Container(
            width: 270,
            height: 220,
            color: TivaColors.surface,
            child: Image.file(
              File(path),
              fit: BoxFit.contain,
              errorBuilder: (_, _, _) => const Center(
                child: Icon(
                  Icons.broken_image_outlined,
                  color: TivaColors.muted,
                  size: 30,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: .08),
        borderRadius: BorderRadius.circular(9),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(attachmentIcon, size: 14, color: TivaColors.cyan),
          const SizedBox(width: 5),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 170),
            child: Text(
              attachment['name'] ?? 'Attachment',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11, color: TivaColors.text),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onLongPress: onLongPress,
      behavior: HitTestBehavior.opaque,
      child: Align(
        alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
        child: Container(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width * .88,
          ),
          margin: const EdgeInsets.only(bottom: 20),
          padding: isUser
              ? const EdgeInsets.symmetric(horizontal: 15, vertical: 11)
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
                    spacing: 8,
                    runSpacing: 8,
                    children: attachments
                        .map(
                          (attachment) => _buildAttachment(context, attachment),
                        )
                        .toList(),
                  ),
                ),
              if (isGeneratingImage)
                Container(
                  width: 300,
                  constraints: const BoxConstraints(minHeight: 190),
                  padding: const EdgeInsets.all(22),
                  decoration: BoxDecoration(
                    color: TivaColors.surface,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: TivaColors.mint.withValues(alpha: .35),
                    ),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const SizedBox(
                        width: 38,
                        height: 38,
                        child: CircularProgressIndicator(
                          strokeWidth: 3,
                          color: TivaColors.mint,
                        ),
                      ),
                      const SizedBox(height: 18),
                      const Text(
                        'Creating your image…',
                        style: TextStyle(
                          color: TivaColors.text,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'TIVA is bringing your idea to life.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: TivaColors.muted, fontSize: 12),
                      ),
                    ],
                  ),
                ),
              if (imagePath != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: GestureDetector(
                    onTap: onOpenImage == null
                        ? null
                        : () => onOpenImage!(imagePath!),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(14),
                      child: Image.file(
                        File(imagePath!),
                        width: 300,
                        height: 300,
                        fit: BoxFit.contain,
                        errorBuilder: (context, error, stackTrace) {
                          return Container(
                            width: 260,
                            height: 100,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: TivaColors.surface,
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: const Text(
                              'Generated image file unavailable',
                              style: TextStyle(color: TivaColors.muted),
                            ),
                          );
                        },
                      ),
                    ),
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
                _MarkdownContent(text: text, onCopyCode: onCopyCode),
              if (!isUser && onShare != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: TextButton.icon(
                    onPressed: onShare,
                    icon: const Icon(Icons.share_rounded, size: 17),
                    label: const Text('Share image'),
                    style: TextButton.styleFrom(
                      foregroundColor: TivaColors.mint,
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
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
                      tooltip: isSpeaking
                          ? 'Stop reading'
                          : 'Read response aloud',
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints(
                        minWidth: 36,
                        minHeight: 36,
                      ),
                      padding: EdgeInsets.zero,
                      onPressed: onSpeak,
                      icon: Icon(
                        isSpeaking
                            ? Icons.stop_rounded
                            : Icons.volume_up_rounded,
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

class _ThinkingIndicator extends StatefulWidget {
  const _ThinkingIndicator();

  @override
  State<_ThinkingIndicator> createState() => _ThinkingIndicatorState();
}

class _ThinkingIndicatorState extends State<_ThinkingIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _scale;

  @override
  void initState() {
    super.initState();

    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    )..repeat(reverse: true);

    _scale = Tween<double>(
      begin: 0.82,
      end: 1.12,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeInOut));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(17, 8, 17, 12),
      child: Align(
        alignment: Alignment.centerLeft,
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, child) {
            return Transform.scale(
              scale: _scale.value,
              child: Text(
                '✦',
                style: const TextStyle(
                  fontSize: 22,
                  height: 1,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFFFFFFFF),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _MarkdownSegment {
  final String? prose;
  final String? code;
  final String language;

  const _MarkdownSegment.prose(this.prose) : code = null, language = '';

  const _MarkdownSegment.code(this.code, this.language) : prose = null;
}

class _MarkdownContent extends StatelessWidget {
  final String text;
  final ValueChanged<String>? onCopyCode;

  const _MarkdownContent({required this.text, this.onCopyCode});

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

      segments.add(_MarkdownSegment.code(codeLines.join('\n'), language));

      index = closing < lines.length ? closing + 1 : lines.length;
    }

    flushProse();
    return segments;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    final markdownStyle = MarkdownStyleSheet.fromTheme(theme).copyWith(
      p: const TextStyle(fontSize: 14, height: 1.48, color: Colors.white),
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

  const _CodeBlock({required this.code, required this.language, this.onCopy});

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    margin: const EdgeInsets.symmetric(vertical: 9),
    decoration: BoxDecoration(
      color: const Color(0xFF101820),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: TivaColors.cyan.withValues(alpha: .22)),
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
                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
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
  const _ConversationSheet({
    required this.conversations,
    required this.activeId,
    required this.onOpen,
    required this.onRename,
    required this.onDelete,
  });
  @override
  State<_ConversationSheet> createState() => _ConversationSheetState();
}

class _ConversationSheetState extends State<_ConversationSheet> {
  final search = TextEditingController();
  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final filtered = widget.conversations
        .where(
          (c) => (c['title'] as String).toLowerCase().contains(
            search.text.toLowerCase(),
          ),
        )
        .toList();
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: GlassPanel(
          padding: const EdgeInsets.fromLTRB(18, 18, 18, 20),
          radius: const BorderRadius.vertical(top: Radius.circular(28)),
          blur: 24,
          tint: const Color(0xFF17285C),
          glow: true,
          child: SizedBox(
            height: MediaQuery.sizeOf(context).height * .72,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Conversation history',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    Text(
                      '${widget.conversations.length}',
                      style: const TextStyle(
                        color: TivaColors.cyan,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 13),
                TextField(
                  controller: search,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    hintText: 'Search conversations',
                    contentPadding: EdgeInsets.symmetric(vertical: 12),
                  ),
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: filtered.isEmpty
                      ? const Center(
                          child: Text(
                            'No conversations found.',
                            style: TextStyle(color: TivaColors.muted),
                          ),
                        )
                      : ListView.separated(
                          itemCount: filtered.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(height: 7),
                          itemBuilder: (context, index) {
                            final item = filtered[index];
                            final active = item['id'] == widget.activeId;
                            final count =
                                (item['messages'] as List? ?? const []).length;
                            return Material(
                              color: Colors.transparent,
                              child: InkWell(
                                borderRadius: BorderRadius.circular(17),
                                onTap: () => widget.onOpen(item),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 10,
                                  ),
                                  decoration: BoxDecoration(
                                    color: active
                                        ? TivaColors.purple.withValues(
                                            alpha: .23,
                                          )
                                        : Colors.white.withValues(alpha: .055),
                                    borderRadius: BorderRadius.circular(17),
                                    border: Border.all(
                                      color: active
                                          ? TivaColors.cyan.withValues(
                                              alpha: .45,
                                            )
                                          : Colors.white.withValues(alpha: .10),
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      const Icon(
                                        Icons.forum_outlined,
                                        color: TivaColors.cyan,
                                        size: 20,
                                      ),
                                      const SizedBox(width: 11),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              item['title'] as String,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                            const SizedBox(height: 3),
                                            Text(
                                              '$count messages',
                                              style: const TextStyle(
                                                fontSize: 10,
                                                color: TivaColors.muted,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      PopupMenuButton<String>(
                                        onSelected: (v) {
                                          if (v == 'rename')
                                            widget.onRename(item);
                                          if (v == 'delete')
                                            widget.onDelete(item);
                                        },
                                        itemBuilder: (_) => const [
                                          PopupMenuItem(
                                            value: 'rename',
                                            child: Text('Rename'),
                                          ),
                                          PopupMenuItem(
                                            value: 'delete',
                                            child: Text('Delete'),
                                          ),
                                        ],
                                        icon: const Icon(
                                          Icons.more_vert,
                                          color: TivaColors.muted,
                                          size: 19,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
