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
        'TIVA couldn't verify your sign-in. Please sign in again and try again.',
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
        final code = decoded['code']?.toString().toUpperCase();

        switch (code) {
          case 'AI_DAILY_LIMIT_REACHED':
            return "TIVA has reached today's AI usage limit. Please try again a little later. 💚";
          case 'UNAUTHENTICATED':
          case 'AUTHENTICATION_REQUIRED':
            return 'Please sign in again to continue using TIVA.';
          case 'RATE_LIMITED':
          case 'TOO_MANY_REQUESTS':
            return 'TIVA is receiving too many requests right now. Please wait a moment and try again.';
          case 'SERVICE_UNAVAILABLE':
          case 'AI_UNAVAILABLE':
            return 'TIVA is temporarily unavailable. Please try again shortly.';
        }

        final nested = decoded['error'];
        final nestedCode = nested is Map
            ? nested['code']?.toString().toUpperCase()
            : null;

        switch (nestedCode) {
          case 'AI_DAILY_LIMIT_REACHED':
            return "TIVA has reached today's AI usage limit. Please try again a little later. 💚";
          case 'UNAUTHENTICATED':
          case 'AUTHENTICATION_REQUIRED':
            return 'Please sign in again to continue using TIVA.';
          case 'RATE_LIMITED':
          case 'TOO_MANY_REQUESTS':
            return 'TIVA is receiving too many requests right now. Please wait a moment and try again.';
          case 'SERVICE_UNAVAILABLE':
          case 'AI_UNAVAILABLE':
            return 'TIVA is temporarily unavailable. Please try again shortly.';
        }
      }
    } catch (_) {}

    return fallback;
  }

  Future<String> analyzeFile({
    required String name,
    required String mimeType,
    required String content,
    String prompt = 'Analyze this file and answer the user accurately.',
    String mode = 'companion',
  }) async {
    if (name.trim().isEmpty || name.length > 255) {
      throw AiServiceException(
        'The file name is missing or too long.',
        showOriginalMessage: true,
      );
    }

    if (content.trim().isEmpty || content.length > 100000) {
      throw AiServiceException(
        'The file is empty or contains too much text to analyze.',
        showOriginalMessage: true,
      );
    }

    if (prompt.length > 4000) {
      throw AiServiceException(
        'The file-analysis instruction is too long.',
        showOriginalMessage: true,
      );
    }

    const supportedMimeTypes = {
      'text/plain',
      'text/markdown',
      'text/csv',
      'text/html',
      'text/xml',
      'application/json',
      'application/pdf',
      'application/rtf',
      'application/msword',
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      'application/vnd.ms-excel',
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
      'application/vnd.ms-powerpoint',
      'application/vnd.openxmlformats-officedocument.presentationml.presentation',
    };

    if (!supportedMimeTypes.contains(mimeType)) {
      throw AiServiceException(
        'This file format is not currently supported for document analysis.',
        showOriginalMessage: true,
      );
    }

    final body = jsonEncode({
      'name': name,
      'mimeType': mimeType,
      'content': content,
      'prompt': prompt,
      'mode': mode,
    });

    if (utf8.encode(body).length > 200 * 1024) {
      throw AiServiceException(
        'This file contains too much extracted text to send safely. Please use a smaller file.',
        showOriginalMessage: true,
      );
    }

    final uri = _endpoint('/v1/files/analyze');
    final headers = await _authenticatedHeaders();

    late final http.Response response;

    try {
      response = await _client
          .post(uri, headers: headers, body: body)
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
        'File analysis is taking longer than expected because the connection is slow. Please try again.',
        showOriginalMessage: true,
      );
    }

    if (response.statusCode != 200) {
      throw AiServiceException(
        _readErrorMessage(
          response.body,
          'TIVA could not analyze that file right now. Please try again.',
        ),
      );
    }

    final decoded = jsonDecode(response.body);

    if (decoded is! Map ||
        decoded['success'] != true ||
        decoded['reply'] is! String) {
      throw AiServiceException(
        'TIVA returned an invalid file-analysis response.',
      );
    }

    final reply = (decoded['reply'] as String).trim();

    if (reply.isEmpty) {
      throw AiServiceException(
        'TIVA could not produce a file-analysis response.',
      );
    }

    return reply;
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
          'TIVA could not analyze that image right now. Please try again.',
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
        'TIVA could not complete your request right now. Please try again.',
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
        'TIVA could not complete your response. Please try again.',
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
          throw AiServiceException(
            'TIVA could not complete the response. Please try again.',
            showOriginalMessage: true,
          );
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

  Future<Uint8List> generateImage(
    String prompt, {
    List<Uint8List> referenceImages = const [],
  }) async {
    final cleanPrompt = prompt.trim();

    if (cleanPrompt.isEmpty || cleanPrompt.length > 2048) {
      throw AiServiceException(
        'Enter an image prompt containing 1–2048 characters.',
        showOriginalMessage: true,
      );
    }

    if (referenceImages.length > 4) {
      throw AiServiceException(
        'You can use up to four reference images.',
        showOriginalMessage: true,
      );
    }

    var totalReferenceBytes = 0;

    for (final image in referenceImages) {
      if (image.isEmpty ||
          image.length > 1200 * 1024 ||
          image.length < 24 ||
          image[0] != 0x89 ||
          image[1] != 0x50 ||
          image[2] != 0x4E ||
          image[3] != 0x47 ||
          image[4] != 0x0D ||
          image[5] != 0x0A ||
          image[6] != 0x1A ||
          image[7] != 0x0A) {
        throw AiServiceException(
          'Reference images must be valid PNG images no larger than 1.2 MB.',
          showOriginalMessage: true,
        );
      }

      totalReferenceBytes += image.length;
    }

    if (totalReferenceBytes > 4 * 1024 * 1024) {
      throw AiServiceException(
        'The combined reference images are too large.',
        showOriginalMessage: true,
      );
    }

    final uri = _endpoint('/v1/images/generate');
    final headers = await _authenticatedHeaders();

    final requestBody = <String, dynamic>{
      'prompt': cleanPrompt,
      'steps': 4,
      'referenceImages': referenceImages
          .map(
            (image) => {
              'mimeType': 'image/png',
              'imageBase64': base64Encode(image),
            },
          )
          .toList(),
    };

    late final http.Response response;

    try {
      response = await _client
          .post(uri, headers: headers, body: jsonEncode(requestBody))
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
          'TIVA could not generate that image right now. Please try again.',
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
    this.showOriginalMessage = true,
  });

  final String message;
  final bool isOffline;
  final bool showOriginalMessage;

  @override
  String toString() => message;
}
