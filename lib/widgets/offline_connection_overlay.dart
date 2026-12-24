import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../theme/tiva_theme.dart';

class OfflineConnectionOverlay extends StatefulWidget {
  const OfflineConnectionOverlay({
    super.key,
    required this.child,
  });

  final Widget child;

  @override
  State<OfflineConnectionOverlay> createState() =>
      _OfflineConnectionOverlayState();
}

class _OfflineConnectionOverlayState
    extends State<OfflineConnectionOverlay> {
  StreamSubscription<dynamic>? _subscription;

  bool _offline = false;
  bool _checking = true;
  bool _retrying = false;

  @override
  void initState() {
    super.initState();
    _initializeConnectivity();
  }

  Future<void> _initializeConnectivity() async {
    try {
      final dynamic result = await Connectivity().checkConnectivity();
      _applyConnectivity(result);

      _subscription =
          Connectivity().onConnectivityChanged.listen(
        _applyConnectivity,
        onError: (_) {
          if (mounted) {
            setState(() {
              _offline = true;
              _checking = false;
            });
          }
        },
      );
    } catch (_) {
      if (mounted) {
        setState(() {
          _offline = true;
          _checking = false;
        });
      }
    }
  }

  void _applyConnectivity(dynamic result) {
    final values = result is List ? result : [result];

    final disconnected = values.isEmpty ||
        values.every(
          (value) => value.toString().split('.').last == 'none',
        );

    if (!mounted) return;

    setState(() {
      _offline = disconnected;
      _checking = false;
    });
  }

  Future<void> _retry() async {
    if (_retrying) return;

    setState(() => _retrying = true);

    try {
      final dynamic result = await Connectivity().checkConnectivity();
      _applyConnectivity(result);
    } catch (_) {
      if (mounted) {
        setState(() => _offline = true);
      }
    } finally {
      if (mounted) {
        setState(() => _retrying = false);
      }
    }
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        widget.child,
        if (!_checking && _offline)
          Positioned(
            top: 8,
            left: 14,
            right: 14,
            child: SafeArea(
              bottom: false,
              child: Material(
                color: Colors.transparent,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFF101810),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: TivaColors.mint.withValues(alpha: 0.35),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.30),
                        blurRadius: 18,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                  child: Row(
                    children: [
                      SvgPicture.asset(
                        'assets/icon/wifi_off.svg',
                        width: 30,
                        height: 30,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text(
                              "You're offline",
                              style: TextStyle(
                                color: TivaColors.text,
                                fontSize: 14,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              'Check your internet connection.',
                              style: TextStyle(
                                color: TivaColors.muted,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      TextButton(
                        onPressed: _retrying ? null : _retry,
                        style: TextButton.styleFrom(
                          foregroundColor: TivaColors.mint,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: _retrying
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: TivaColors.mint,
                                ),
                              )
                            : const Text(
                                'RETRY',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.5,
                                ),
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
