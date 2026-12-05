import 'dart:convert';

import 'package:http/http.dart' as http;

/// Retrieves real project diagnostics from the TIVA Python backend.
class DeveloperService {
  DeveloperService({http.Client? client})
      : _client = client ?? http.Client();

  final http.Client _client;

  static const String _baseUrl = String.fromEnvironment(
    'TIVA_API_BASE_URL',
    defaultValue: 'http://127.0.0.1:8765',
  );

  Future<Map<String, dynamic>> getDiagnostics() async {
    final uri = Uri.parse('$_baseUrl/v1/developer/diagnostics');

    try {
      final response = await _client
          .get(uri, headers: const {'Accept': 'application/json'})
          .timeout(const Duration(seconds: 100));

      final dynamic decoded = jsonDecode(response.body);

      if (response.statusCode != 200) {
        final detail = decoded is Map && decoded['detail'] is String
            ? decoded['detail'] as String
            : 'Diagnostics request failed with HTTP ${response.statusCode}.';

        throw DeveloperServiceException(detail);
      }

      if (decoded is! Map<String, dynamic>) {
        throw DeveloperServiceException(
          'The diagnostics backend returned an invalid report.',
        );
      }

      return decoded;
    } on DeveloperServiceException {
      rethrow;
    } catch (error) {
      throw DeveloperServiceException(
        'Could not connect to the TIVA diagnostics backend: $error',
      );
    }
  }

  void close() => _client.close();
}

class DeveloperServiceException implements Exception {
  DeveloperServiceException(this.message);

  final String message;

  @override
  String toString() => message;
}
