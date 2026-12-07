import 'dart:convert';

import 'package:http/http.dart' as http;

/// Retrieves real service health from the TIVA Cloudflare Worker.
/// It does not claim to inspect source files stored on the user's device.
class DeveloperService {
  DeveloperService({http.Client? client})
      : _client = client ?? http.Client();

  final http.Client _client;

  static const String _baseUrl = String.fromEnvironment(
    'TIVA_API_BASE_URL',
    defaultValue: '',
  );

  Future<Map<String, dynamic>> getDiagnostics() async {
    final base = _baseUrl.trim();

    if (base.isEmpty) {
      throw DeveloperServiceException(
        'TIVA Cloud API address has not been configured.',
      );
    }

    final uri = Uri.tryParse(base);

    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      throw DeveloperServiceException(
        'TIVA Cloud API must use a valid HTTPS address.',
      );
    }

    try {
      final response = await _client
          .get(
            uri.resolve('/health'),
            headers: const {'Accept': 'application/json'},
          )
          .timeout(const Duration(seconds: 30));

      if (response.statusCode != 200) {
        throw DeveloperServiceException(
          'Cloud health check returned HTTP ${response.statusCode}.',
        );
      }

      final dynamic decoded = jsonDecode(response.body);

      if (decoded is! Map<String, dynamic> ||
          decoded['success'] != true) {
        throw DeveloperServiceException(
          'The Cloudflare Worker returned an invalid health report.',
        );
      }

      final aiConnected = decoded['ai'] == 'connected';
      final serviceOnline = decoded['status'] == 'online';

      final analysis = <Map<String, dynamic>>[
        {
          'severity': serviceOnline ? 'information' : 'warning',
          'category': 'cloud_api',
          'message': serviceOnline
              ? 'TIVA Cloud API is online.'
              : 'TIVA Cloud API is not reporting an online status.',
        },
        {
          'severity': aiConnected ? 'information' : 'warning',
          'category': 'workers_ai',
          'message': aiConnected
              ? 'Workers AI binding is connected.'
              : 'Workers AI binding is not connected.',
        },
        {
          'severity': 'information',
          'category': 'project_diagnostics',
          'message':
              'Local source files have not been inspected by this cloud health check.',
        },
      ];

      return {
        'status': serviceOnline && aiConnected
            ? 'healthy'
            : 'attention_required',
        'version': decoded['version']?.toString() ?? 'unknown',
        'summary': {
          'errors': 0,
          'warnings': (serviceOnline ? 0 : 1) +
              (aiConnected ? 0 : 1),
          'information': analysis.length,
        },
        'github_actions': {
          'status': 'unverified',
          'matches_local_commit': null,
          'run_id': null,
          'tested_commit': null,
        },
        'analysis': analysis,
        'cloud': {
          'service': decoded['service']?.toString() ?? 'unknown',
          'status': decoded['status']?.toString() ?? 'unknown',
          'ai': decoded['ai']?.toString() ?? 'unknown',
          'model': decoded['model']?.toString() ?? 'unknown',
          'authentication':
              decoded['authentication']?.toString() ?? 'unknown',
        },
      };
    } on DeveloperServiceException {
      rethrow;
    } catch (error) {
      throw DeveloperServiceException(
        'Could not retrieve TIVA Cloud health: $error',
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
