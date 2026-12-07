import 'package:flutter/material.dart';

import '../services/developer_service.dart';
import '../theme/tiva_theme.dart';
import '../widgets/glass_panel.dart';

class DeveloperScreen extends StatefulWidget {
  const DeveloperScreen({super.key});

  @override
  State<DeveloperScreen> createState() => _DeveloperScreenState();
}

class _DeveloperScreenState extends State<DeveloperScreen> {
  final DeveloperService _service = DeveloperService();

  Map<String, dynamic>? _report;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadDiagnostics();
  }

  Future<void> _loadDiagnostics() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }

    try {
      final result = await _service.getDiagnostics();

      if (!mounted) return;

      setState(() {
        _report = result;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;

      setState(() {
        _error = error.toString();
        _loading = false;
      });
    }
  }

  @override
  void dispose() {
    _service.close();
    super.dispose();
  }

  Color _statusColor(String status) {
    switch (status.toLowerCase()) {
      case 'healthy':
      case 'success':
        return const Color(0xFF55E6A5);
      case 'issues_found':
      case 'failed':
        return const Color(0xFFFF647C);
      case 'attention_required':
      case 'ci_in_progress':
        return const Color(0xFFFFC76A);
      default:
        return TivaColors.cyan;
    }
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      color: TivaColors.cyan,
      backgroundColor: TivaColors.surface,
      onRefresh: _loadDiagnostics,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 30),
        children: [
          _header(),
          const SizedBox(height: 18),
          if (_loading && _report == null)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 70),
              child: Center(
                child: CircularProgressIndicator(color: TivaColors.cyan),
              ),
            )
          else if (_error != null && _report == null)
            _connectionError()
          else if (_report != null) ...[
            _healthCard(),
            const SizedBox(height: 14),
            _summaryCards(),
            const SizedBox(height: 22),
            _githubCard(),
            const SizedBox(height: 22),
            _findingsSection(),
          ],
          if (_error != null && _report != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                'Refresh failed: $_error',
                style: const TextStyle(color: Color(0xFFFFC76A)),
              ),
            ),
          if (_loading && _report != null)
            const Padding(
              padding: EdgeInsets.all(12),
              child: LinearProgressIndicator(color: TivaColors.cyan),
            ),
        ],
      ),
    );
  }

  Widget _header() {
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: const [
              Text(
                'Developer Studio',
                style: TextStyle(fontSize: 23, fontWeight: FontWeight.w900),
              ),
              SizedBox(height: 5),
              Text(
                'Inspect, understand and maintain your project.',
                style: TextStyle(color: TivaColors.muted, fontSize: 11),
              ),
            ],
          ),
        ),
        IconButton(
          onPressed: _loading ? null : _loadDiagnostics,
          tooltip: 'Refresh diagnostics',
          icon: const Icon(Icons.refresh_rounded, color: TivaColors.cyan),
        ),
      ],
    );
  }

  Widget _connectionError() {
    return GlassPanel(
      glow: true,
      child: Column(
        children: [
          const Icon(
            Icons.cloud_off_rounded,
            size: 42,
            color: Color(0xFFFFC76A),
          ),
          const SizedBox(height: 12),
          const Text(
            'Backend unavailable',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 8),
          Text(
            _error ?? 'Unable to retrieve diagnostics.',
            textAlign: TextAlign.center,
            style: const TextStyle(color: TivaColors.muted, fontSize: 12),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _loadDiagnostics,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('Try again'),
          ),
        ],
      ),
    );
  }

  Widget _healthCard() {
    final status = _report?['status']?.toString() ?? 'unknown';
    final color = _statusColor(status);

    return GlassPanel(
      glow: true,
      padding: const EdgeInsets.all(19),
      child: Row(
        children: [
          Container(
            width: 53,
            height: 53,
            decoration: BoxDecoration(
              color: color.withValues(alpha: .13),
              borderRadius: BorderRadius.circular(17),
            ),
            child: Icon(Icons.monitor_heart_rounded, color: color, size: 29),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'PROJECT HEALTH',
                  style: TextStyle(
                    color: TivaColors.muted,
                    fontSize: 9,
                    letterSpacing: 1.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  status.replaceAll('_', ' ').toUpperCase(),
                  style: TextStyle(
                    color: color,
                    fontSize: 17,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                Text(
                  'TIVA Developer Diagnostics v${_report?['version'] ?? '-'}',
                  style: const TextStyle(
                    color: TivaColors.muted,
                    fontSize: 10,
                  ),
                ),
              ],
            ),
          ),
          Icon(Icons.verified_rounded, color: color, size: 27),
        ],
      ),
    );
  }

  Widget _summaryCards() {
    final summary = _report?['summary'];
    final data = summary is Map ? summary : <String, dynamic>{};

    return Row(
      children: [
        Expanded(
          child: _metric(
            'Errors',
            data['errors'],
            Icons.error_outline_rounded,
            const Color(0xFFFF647C),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _metric(
            'Warnings',
            data['warnings'],
            Icons.warning_amber_rounded,
            const Color(0xFFFFC76A),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _metric(
            'Information',
            data['information'],
            Icons.info_outline_rounded,
            TivaColors.cyan,
          ),
        ),
      ],
    );
  }

  Widget _metric(String title, dynamic value, IconData icon, Color color) {
    return GlassPanel(
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
      radius: BorderRadius.circular(17),
      child: Column(
        children: [
          Icon(icon, color: color, size: 22),
          const SizedBox(height: 8),
          Text(
            '${value ?? 0}',
            style: const TextStyle(fontSize: 23, fontWeight: FontWeight.w900),
          ),
          const SizedBox(height: 3),
          Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(color: TivaColors.muted, fontSize: 9),
          ),
        ],
      ),
    );
  }

  Widget _githubCard() {
    final dynamic raw = _report?['github_actions'];
    final ci = raw is Map ? raw : <String, dynamic>{};

    final status = ci['status']?.toString() ?? 'unverified';
    final matches = ci['matches_local_commit'] == true;
    final color = _statusColor(status);

    return GlassPanel(
      padding: const EdgeInsets.all(17),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.code_rounded, color: TivaColors.cyan, size: 21),
              SizedBox(width: 9),
              Text(
                'GITHUB ACTIONS',
                style: TextStyle(fontWeight: FontWeight.w900, letterSpacing: 1),
              ),
            ],
          ),
          const SizedBox(height: 15),
          Row(
            children: [
              Expanded(
                child: Text(
                  status.toUpperCase(),
                  style: TextStyle(
                    color: color,
                    fontWeight: FontWeight.w900,
                    fontSize: 17,
                  ),
                ),
              ),
              Icon(
                matches ? Icons.verified_rounded : Icons.help_outline_rounded,
                color: matches ? color : TivaColors.muted,
              ),
              const SizedBox(width: 5),
              Text(
                matches ? 'Commit verified' : 'Commit not verified',
                style: const TextStyle(
                  color: TivaColors.muted,
                  fontSize: 10,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          _detailRow('Run ID', '${ci['run_id'] ?? 'Unavailable'}'),
          _detailRow(
            'Tested commit',
            ci['tested_commit']?.toString() ?? 'Unavailable',
          ),
        ],
      ),
    );
  }

  Widget _detailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 94,
            child: Text(
              label,
              style: const TextStyle(color: TivaColors.muted, fontSize: 10),
            ),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: const TextStyle(fontSize: 10),
            ),
          ),
        ],
      ),
    );
  }

  Widget _findingsSection() {
    final dynamic raw = _report?['analysis'];
    final findings = raw is List ? raw : <dynamic>[];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                'Diagnostic Findings',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
              ),
            ),
            Text(
              '${findings.length} items',
              style: const TextStyle(color: TivaColors.muted, fontSize: 10),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (findings.isEmpty)
          const GlassPanel(
            child: Text(
              'No diagnostic findings were returned.',
              style: TextStyle(color: TivaColors.muted),
            ),
          ),
        ...findings.map((item) {
          final finding = item is Map
              ? Map<String, dynamic>.from(item)
              : <String, dynamic>{};

          return _findingCard(finding);
        }),
      ],
    );
  }

  Widget _findingCard(Map<String, dynamic> finding) {
    final severity = (finding['severity']?.toString() ?? 'INFO').toUpperCase();
    final color = _statusColor(
      severity == 'ERROR'
          ? 'failed'
          : severity == 'WARNING'
              ? 'attention_required'
              : 'healthy',
    );

    final file = finding['file']?.toString();
    final line = finding['line'];

    return Padding(
      padding: const EdgeInsets.only(bottom: 11),
      child: GlassPanel(
        padding: const EdgeInsets.all(15),
        radius: BorderRadius.circular(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.circle, color: color, size: 9),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    finding['category']?.toString() ?? 'Diagnostic',
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                ),
                Text(
                  severity,
                  style: TextStyle(
                    color: color,
                    fontSize: 9,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              finding['message']?.toString() ?? 'No message provided.',
              style: const TextStyle(fontSize: 12, height: 1.45),
            ),
            if (file != null) ...[
              const SizedBox(height: 9),
              Text(
                '$file${line == null ? '' : ':$line'}',
                style: const TextStyle(
                  color: TivaColors.cyan,
                  fontSize: 10,
                ),
              ),
            ],
            if (finding['explanation'] != null) ...[
              const SizedBox(height: 12),
              const Text(
                'EXPLANATION',
                style: TextStyle(
                  color: TivaColors.muted,
                  fontSize: 9,
                  letterSpacing: 1,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                finding['explanation'].toString(),
                style: const TextStyle(fontSize: 11, height: 1.45),
              ),
            ],
            if (finding['recommendation'] != null) ...[
              const SizedBox(height: 12),
              const Text(
                'RECOMMENDATION',
                style: TextStyle(
                  color: TivaColors.cyan,
                  fontSize: 9,
                  letterSpacing: 1,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                finding['recommendation'].toString(),
                style: const TextStyle(
                  color: TivaColors.muted,
                  fontSize: 11,
                  height: 1.45,
                ),
              ),
            ],
            if (finding['verification'] != null) ...[
              const SizedBox(height: 10),
              Text(
                'Verification: ${finding['verification']}',
                style: const TextStyle(
                  color: TivaColors.muted,
                  fontSize: 10,
                  height: 1.4,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
