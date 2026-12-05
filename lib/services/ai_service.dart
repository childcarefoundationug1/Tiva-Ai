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
    defaultValue: 'http://10.0.2.2:8765',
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

  void close() => _client.close();
}

class AiServiceException implements Exception {
  AiServiceException(this.message);

  final String message;

  @override
  String toString() => message;
}
