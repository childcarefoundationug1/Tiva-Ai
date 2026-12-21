import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;

/// Configure with --dart-define=TIVA_API_BASE_URL=...
/// Private provider credentials must remain on the backend.
class AiService {
  AiService({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  static const String _baseUrl = String.fromEnvironment(
    'TIVA_API_BASE_URL',
    defaultValue: '',
  );

  Uri _endpoint(String path) {
    final base = _baseUrl.trim();

    if (base.isEmpty) {
      throw AiServiceException(
        'TIVA Cloud API address has not been configured.',
        showOriginalMessage: true,
      );
    }

    final uri = Uri.tryParse(base);

    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      throw AiServiceException(
        'TIVA Cloud API must use a valid HTTPS address.',
        showOriginalMessage: true,
      );
    }

    return uri.resolve(path);
  }

  Future<Map<String, String>> _authenticatedHeaders() async {
    final user = FirebaseAuth.instance.currentUser;

    if (user == null) {
      throw AiServiceException(
        'Please sign in to your TIVA AI account first.',
        showOriginalMessage: true,
      );
    }

    final token = await user.getIdToken();

    if (token == null || token.isEmpty) {
      throw AiServiceException(
        'Could not obtain your Firebase authentication token.',
        showOriginalMessage: true,
      );
    }

    return {
      'Content-Type': 'application/json',
      'Authorization': 'Bearer $token',
    };
  }

  String _readErrorMessage(String body, String fallback) {
    try {
      final decoded = jsonDecode(body);

      if (decoded is Map) {
        if (decoded['error'] is String) {
          return decoded['error'] as String;
        }

        if (decoded['detail'] is String) {
          return decoded['detail'] as String;
        }
      }
    } catch (_) {}

    return fallback;
  }

  Future<String> analyzeImage({
    required Uint8List imageBytes,
    required String mimeType,
    required String prompt,
    String mode = 'companion',
  }) async {
    if (imageBytes.isEmpty || imageBytes.length > 5 * 1024 * 1024) {
      throw AiServiceException(
        'Images must be no larger than 5 MB.',
        showOriginalMessage: true,
      );
    }

    if (!const {'image/jpeg', 'image/png', 'image/webp'}.contains(mimeType)) {
      throw AiServiceException(
        'TIVA currently supports JPEG, PNG and WebP images.',
        showOriginalMessage: true,
      );
    }

    final uri = _endpoint('/v1/vision');
    final headers = await _authenticatedHeaders();

    late final http.Response response;

    try {
      response = await _client
          .post(
            uri,
            headers: headers,
            body: jsonEncode({
              'prompt': prompt,
              'mimeType': mimeType,
              'imageBase64': base64Encode(imageBytes),
              'mode': mode,
            }),
          )
          .timeout(const Duration(seconds: 180));
    } on SocketException {
      throw AiServiceException(
        'Your internet connection was interrupted. Check your connection and try again.',
        isOffline: true,
        showOriginalMessage: true,
      );
    } on http.ClientException {
      throw AiServiceException(
        'Your internet connection was interrupted. Check your connection and try again.',
        isOffline: true,
        showOriginalMessage: true,
      );
    } on TimeoutException {
      throw AiServiceException(
        'TIVA is taking longer than expected because the connection is slow. Please try again.',
        showOriginalMessage: true,
      );
    }

    if (response.statusCode != 200) {
      throw AiServiceException(
        _readErrorMessage(
          response.body,
          'Image analysis failed with HTTP ${response.statusCode}.',
        ),
      );
    }

    final decoded = jsonDecode(response.body);

    if (decoded is! Map ||
        decoded['success'] != true ||
        decoded['reply'] is! String) {
      throw AiServiceException(
        'TIVA returned an invalid image-analysis response.',
      );
    }

    final reply = (decoded['reply'] as String).trim();

    if (reply.isEmpty) {
      throw AiServiceException(
        'TIVA could not produce an image-analysis response.',
      );
    }

    return reply;
  }

  Future<String> sendMessage(
    List<Map<String, String>> messages, {
    List<String> memories = const [],
    String mode = 'companion',
  }) async {
    final uri = _endpoint('/v1/chat');
    final headers = await _authenticatedHeaders();

    late final http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: headers,
            body: jsonEncode({
              'messages': messages,
              'memories': memories.take(30).toList(),
              'mode': mode,
            }),
          )
          .timeout(const Duration(seconds: 180));
    } on SocketException {
      throw AiServiceException(
        'Your internet connection was interrupted. Check your connection and try again.',
        isOffline: true,
        showOriginalMessage: true,
      );
    } on http.ClientException {
      throw AiServiceException(
        'Your internet connection was interrupted. Check your connection and try again.',
        isOffline: true,
        showOriginalMessage: true,
      );
    } on TimeoutException {
      throw AiServiceException(
        'TIVA is taking longer than expected because the connection is slow. Please try again.',
        showOriginalMessage: true,
      );
    }

    if (response.statusCode != 200) {
      final message = _readErrorMessage(
        response.body,
        'AI service returned HTTP ${response.statusCode}.',
      );

      throw AiServiceException(message);
    }

    final decoded = jsonDecode(response.body);

    if (decoded is! Map || decoded['reply'] is! String) {
      throw AiServiceException('The AI service returned an invalid response.');
    }

    return (decoded['reply'] as String).trim();
  }

  Stream<String> sendMessageStream(
    List<Map<String, String>> messages, {
    List<String> memories = const [],
    String mode = 'companion',
    Future<void>? abortTrigger,
  }) async* {
    final headers = await _authenticatedHeaders();
    final request =
        http.AbortableRequest(
            'POST',
            _endpoint('/v1/chat/stream'),
            abortTrigger: abortTrigger,
          )
          ..headers.addAll(headers)
          ..headers['Accept'] = 'text/event-stream'
          ..body = jsonEncode({
            'messages': messages,
            'memories': memories.take(30).toList(),
            'mode': mode,
          });

    late final http.StreamedResponse response;
    try {
      response = await _client
          .send(request)
          .timeout(const Duration(seconds: 180));
    } on SocketException {
      throw AiServiceException(
        'Your internet connection was interrupted. Check your connection and try again.',
        isOffline: true,
        showOriginalMessage: true,
      );
    } on http.ClientException {
      throw AiServiceException(
        'Your internet connection was interrupted. Check your connection and try again.',
        isOffline: true,
        showOriginalMessage: true,
      );
    } on TimeoutException {
      throw AiServiceException(
        'TIVA is taking longer than expected because the connection is slow. Please try again.',
        showOriginalMessage: true,
      );
    }

    if (response.statusCode != 200) {
      late final String body;
      try {
        body = await response.stream.bytesToString().timeout(
          const Duration(seconds: 180),
        );
      } on SocketException {
        throw AiServiceException(
          'Your internet connection was interrupted. Check your connection and try again.',
          isOffline: true,
          showOriginalMessage: true,
        );
      } on http.ClientException {
        throw AiServiceException(
          'Your internet connection was interrupted. Check your connection and try again.',
          isOffline: true,
          showOriginalMessage: true,
        );
      } on TimeoutException {
        throw AiServiceException(
          'TIVA is taking longer than expected because the connection is slow. Please try again.',
          showOriginalMessage: true,
        );
      }
      final message = _readErrorMessage(
        body,
        'AI streaming service returned HTTP ${response.statusCode}.',
      );

      throw AiServiceException(message);
    }

    var completed = false;

    try {
      await for (final line
          in response.stream
              .transform(utf8.decoder)
              .transform(const LineSplitter())
              .timeout(const Duration(seconds: 120))) {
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

        if (event['done'] == true) {
          completed = true;
          break;
        }
      }
    } on SocketException {
      throw AiServiceException(
        'Your internet connection was interrupted. Check your connection and try again.',
        isOffline: true,
        showOriginalMessage: true,
      );
    } on http.ClientException {
      throw AiServiceException(
        'Your internet connection was interrupted. Check your connection and try again.',
        isOffline: true,
        showOriginalMessage: true,
      );
    } on TimeoutException {
      throw AiServiceException(
        'TIVA is taking longer than expected because the connection is slow. Please try again.',
        showOriginalMessage: true,
      );
    }

    if (!completed) {
      throw AiServiceException(
        'The connection ended before TIVA completed its response. Please try again.',
        showOriginalMessage: true,
      );
    }
  }

  Future<Uint8List> generateImage(String prompt) async {
    final cleanPrompt = prompt.trim();

    if (cleanPrompt.isEmpty || cleanPrompt.length > 2048) {
      throw AiServiceException(
        'Enter an image prompt containing 1–2048 characters.',
        showOriginalMessage: true,
      );
    }

    final uri = _endpoint('/v1/images/generate');
    final headers = await _authenticatedHeaders();

    late final http.Response response;

    try {
      response = await _client
          .post(
            uri,
            headers: headers,
            body: jsonEncode({'prompt': cleanPrompt, 'steps': 4}),
          )
          .timeout(const Duration(seconds: 180));
    } on SocketException {
      throw AiServiceException(
        'Your internet connection was interrupted. Check your connection and try again.',
        isOffline: true,
        showOriginalMessage: true,
      );
    } on http.ClientException {
      throw AiServiceException(
        'Your internet connection was interrupted. Check your connection and try again.',
        isOffline: true,
        showOriginalMessage: true,
      );
    } on TimeoutException {
      throw AiServiceException(
        'Image generation is taking longer than expected because the connection is slow. Please try again.',
        showOriginalMessage: true,
      );
    }

    if (response.statusCode != 200) {
      throw AiServiceException(
        _readErrorMessage(
          utf8.decode(response.bodyBytes, allowMalformed: true),
          'Image generation failed with HTTP ${response.statusCode}.',
        ),
      );
    }

    final contentType = response.headers['content-type']?.toLowerCase() ?? '';
    final bytes = response.bodyBytes;

    if (!contentType.startsWith('image/jpeg') ||
        bytes.length < 3 ||
        bytes.length > 10 * 1024 * 1024 ||
        bytes[0] != 0xFF ||
        bytes[1] != 0xD8 ||
        bytes[2] != 0xFF) {
      throw AiServiceException('TIVA received an invalid generated image.');
    }

    return Uint8List.fromList(bytes);
  }

  void close() => _client.close();
}

class AiServiceException implements Exception {
  AiServiceException(
    this.message, {
    this.isOffline = false,
    this.showOriginalMessage = false,
  });

  final String message;
  final bool isOffline;
  final bool showOriginalMessage;

  @override
  String toString() => message;
}
