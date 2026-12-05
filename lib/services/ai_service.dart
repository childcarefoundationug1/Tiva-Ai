import 'dart:convert';
import 'package:http/http.dart' as http;

/// Configure with --dart-define=TIVA_API_BASE_URL=...
/// Private provider credentials must remain on the backend.
class AiService {
  AiService({http.Client? client})
      : _client = client ?? http.Client();

  final http.Client _client;

  static const String _baseUrl = String.fromEnvironment(
    'TIVA_API_BASE_URL',
    defaultValue: 'http://127.0.0.1:8765',
  );

  Future<String> sendMessage(
    List<Map<String, String>> messages, {
    List<String> memories = const [],
    String mode = 'companion',
  }) async {
    final uri = Uri.parse('$_baseUrl/v1/chat');

    final response = await _client
        .post(
          uri,
          headers: const {
            'Content-Type': 'application/json',
          },
          body: jsonEncode({
            'messages': messages,
            'memories': memories.take(30).toList(),
            'mode': mode,
          }),
        )
        .timeout(const Duration(seconds: 100));

    if (response.statusCode != 200) {
      var message =
          'AI service returned HTTP ${response.statusCode}.';

      try {
        final body = jsonDecode(response.body);

        if (body is Map && body['detail'] is String) {
          message = body['detail'] as String;
        }
      } catch (_) {}

      throw AiServiceException(message);
    }

    final decoded = jsonDecode(response.body);

    if (decoded is! Map || decoded['reply'] is! String) {
      throw AiServiceException(
        'The AI service returned an invalid response.',
      );
    }

    return (decoded['reply'] as String).trim();
  }

  Stream<String> sendMessageStream(
    List<Map<String, String>> messages, {
    List<String> memories = const [],
    String mode = 'companion',
  }) async* {
    final request = http.Request(
      'POST',
      Uri.parse('$_baseUrl/v1/chat/stream'),
    )
      ..headers['Content-Type'] = 'application/json'
      ..headers['Accept'] = 'text/event-stream'
      ..body = jsonEncode({
        'messages': messages,
        'memories': memories.take(30).toList(),
        'mode': mode,
      });

    final response = await _client
        .send(request)
        .timeout(const Duration(seconds: 100));

    if (response.statusCode != 200) {
      final body = await response.stream.bytesToString();
      var message = 'AI streaming service returned HTTP ${response.statusCode}.';

      try {
        final decoded = jsonDecode(body);
        if (decoded is Map && decoded['detail'] is String) {
          message = decoded['detail'] as String;
        }
      } catch (_) {}

      throw AiServiceException(message);
    }

    await for (final line in response.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .timeout(const Duration(seconds: 100))) {
      if (!line.startsWith('data:')) continue;

      final payload = line.substring(5).trim();
      if (payload.isEmpty) continue;

      final event = jsonDecode(payload);

      if (event is! Map) continue;

      if (event['error'] is String) {
        throw AiServiceException(event['error'] as String);
      }

      if (event['text'] is String) {
        yield event['text'] as String;
      }

      if (event['done'] == true) return;
    }
  }

  void close() => _client.close();
}

class AiServiceException implements Exception {
  AiServiceException(this.message);

  final String message;

  @override
  String toString() => message;
}
