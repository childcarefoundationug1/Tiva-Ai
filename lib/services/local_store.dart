import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Local-only persistence for conversations and user-controlled memory.
/// Conversation storage is versioned so the previous single-chat history can migrate safely.
class LocalStore {
  static const _historyKey = 'tiva_chat_history_v1';
  static const _conversationsKey = 'tiva_conversations_v1';
  static const _memoryKey = 'tiva_memory_items_v1';

  Future<List<Map<String, dynamic>>> loadConversations() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_conversationsKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          return decoded
              .whereType<Map>()
              .map((entry) {
                final messages =
                    (entry['messages'] is List
                            ? entry['messages'] as List
                            : const [])
                        .whereType<Map>()
                        .map(
                          (m) => <String, dynamic>{
                            'role': m['role']?.toString() ?? '',
                            'content': m['content']?.toString() ?? '',
                            if (m['imagePath'] is String)
                              'imagePath': m['imagePath'],
                            if (m['sentAt'] is String) 'sentAt': m['sentAt'],
                            if (m['attachments'] is List)
                              'attachments': (m['attachments'] as List)
                                  .whereType<Map>()
                                  .map(
                                    (a) => <String, String>{
                                      'name': a['name']?.toString() ?? '',
                                      'extension':
                                          a['extension']?.toString() ?? '',
                                      if (a['path'] is String)
                                        'path': a['path'].toString(),
                                    },
                                  )
                                  .where((a) => a['name']!.isNotEmpty)
                                  .toList(),
                          },
                        )
                        .where(
                          (m) =>
                              (m['role'] == 'user' ||
                                  m['role'] == 'assistant') &&
                              (m['content']!.isNotEmpty ||
                                  (m['imagePath'] is String &&
                                      (m['imagePath'] as String).isNotEmpty) ||
                                  (m['attachments'] is List &&
                                      (m['attachments'] as List).isNotEmpty)),
                        )
                        .toList();
                return <String, dynamic>{
                  'id': entry['id']?.toString() ?? '',
                  'title': entry['title']?.toString() ?? 'New conversation',
                  'updatedAt': entry['updatedAt']?.toString() ?? '',
                  'messages': messages,
                };
              })
              .where((c) => (c['id'] as String).isNotEmpty)
              .toList()
            ..sort(
              (a, b) => (b['updatedAt'] as String).compareTo(
                a['updatedAt'] as String,
              ),
            );
        }
      } catch (_) {
        // Keep the original preference untouched if recovery is needed.
      }
    }

    // One-time migration from Stage 6's single conversation history.
    final legacy = await loadHistory();
    if (legacy.isEmpty) return [];
    final now = DateTime.now().toIso8601String();
    final migrated = <Map<String, dynamic>>[
      {
        'id': 'migrated-${DateTime.now().millisecondsSinceEpoch}',
        'title': _titleFrom(legacy),
        'updatedAt': now,
        'messages': legacy,
      },
    ];
    await _writeConversations(migrated);
    return migrated;
  }

  Future<void> _writeConversations(
    List<Map<String, dynamic>> conversations,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_conversationsKey, jsonEncode(conversations));
  }

  Future<void> saveConversation(
    String id,
    String title,
    List<Map<String, dynamic>> messages,
  ) async {
    final all = await loadConversations();
    final index = all.indexWhere((c) => c['id'] == id);
    final item = <String, dynamic>{
      'id': id,
      'title': title.trim().isEmpty ? _titleFrom(messages) : title.trim(),
      'updatedAt': DateTime.now().toIso8601String(),
      'messages': messages.length > 100
          ? messages.sublist(messages.length - 100)
          : messages,
    };
    if (index >= 0) {
      all[index] = item;
    } else {
      all.add(item);
    }
    all.sort(
      (a, b) => (b['updatedAt'] as String).compareTo(a['updatedAt'] as String),
    );
    if (all.length > 60) all.removeRange(60, all.length);
    await _writeConversations(all);
  }

  Future<void> renameConversation(String id, String title) async {
    final all = await loadConversations();
    final index = all.indexWhere((c) => c['id'] == id);
    if (index < 0) return;
    all[index]['title'] = title.trim().isEmpty
        ? 'New conversation'
        : title.trim();
    all[index]['updatedAt'] = DateTime.now().toIso8601String();
    await _writeConversations(all);
  }

  Future<void> deleteConversation(String id) async {
    final all = await loadConversations();
    all.removeWhere((c) => c['id'] == id);
    await _writeConversations(all);
  }

  Future<void> clearConversations() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_conversationsKey);
    await prefs.remove(_historyKey);
  }

  String _titleFrom(List<Map<String, dynamic>> messages) {
    final first = messages.firstWhere(
      (m) => m['role'] == 'user',
      orElse: () => {'content': 'New conversation'},
    );
    final value = (first['content'] ?? 'New conversation')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (value.isEmpty) return 'New conversation';
    return value.length > thirty ? '${value.substring(0, 30)}…' : value;
  }

  static const int thirty = 30;

  // Stage 6 compatibility helpers retained for older screens and migrations.
  Future<List<Map<String, String>>> loadHistory() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_historyKey);
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map>()
          .map(
            (item) => {
              'role': item['role']?.toString() ?? '',
              'content': item['content']?.toString() ?? '',
            },
          )
          .where(
            (item) => item['role'] == 'user' || item['role'] == 'assistant',
          )
          .where((item) => item['content']!.isNotEmpty)
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> saveHistory(List<Map<String, String>> messages) async {
    final prefs = await SharedPreferences.getInstance();
    final bounded = messages.length > 100
        ? messages.sublist(messages.length - 100)
        : messages;
    await prefs.setString(_historyKey, jsonEncode(bounded));
  }

  Future<List<String>> loadMemories() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getStringList(_memoryKey) ?? [];
  }

  Future<void> addMemory(String value) async {
    final clean = value.trim();
    if (clean.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final items = prefs.getStringList(_memoryKey) ?? [];
    if (!items.contains(clean)) items.add(clean);
    await prefs.setStringList(_memoryKey, items);
  }

  Future<void> deleteMemory(String value) async {
    final prefs = await SharedPreferences.getInstance();
    final items = prefs.getStringList(_memoryKey) ?? [];
    items.remove(value);
    await prefs.setStringList(_memoryKey, items);
  }

  Future<void> clearMemories() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_memoryKey);
  }

  Future<void> clearHistory() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_historyKey);
  }
}
