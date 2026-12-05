import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

/// Lightweight on-device storage for this first Android implementation.
/// It stores chat history and user memory locally on the device.
class LocalStore {
  static const _historyKey = 'tiva_chat_history_v1';
  static const _memoryKey = 'tiva_memory_items_v1';

  Future<List<Map<String, String>>> loadHistory() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_historyKey);
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded.whereType<Map>().map((item) => {
        'role': item['role']?.toString() ?? '',
        'content': item['content']?.toString() ?? '',
      }).where((item) => item['role'] == 'user' || item['role'] == 'assistant')
       .where((item) => item['content']!.isNotEmpty).toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> saveHistory(List<Map<String, String>> messages) async {
    final prefs = await SharedPreferences.getInstance();
    // Bound storage growth: retain the latest 100 messages.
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
