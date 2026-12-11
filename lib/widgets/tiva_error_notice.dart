import 'package:flutter/material.dart';

const String tivaGeneralErrorMessage =
    '✨ TIVA is an AI and can sometimes make mistakes. Sorry! Please try again later.';

const String tivaOfflineMessage =
    'Please check your internet connection and try again later.';

void showTivaErrorNotice(
  BuildContext context, {
  required bool isOffline,
}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;

  messenger.hideCurrentSnackBar();

  messenger.showSnackBar(
    SnackBar(
      duration: const Duration(seconds: 15),
      behavior: SnackBarBehavior.floating,
      backgroundColor: const Color(0xFF252525),
      content: Row(
        children: [
          if (isOffline) ...[
            const SizedBox(
              width: 24,
              height: 24,
              child: CustomPaint(
                painter: _WifiOffPainter(),
              ),
            ),
            const SizedBox(width: 12),
          ],
          Expanded(
            child: Text(
              isOffline
                  ? tivaOfflineMessage
                  : tivaGeneralErrorMessage,
              style: const TextStyle(
                color: Colors.white,
                fontFamily: 'monospace',
                fontSize: 12,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class _WifiOffPainter extends CustomPainter {
  const _WifiOffPainter();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 24, size.height / 24);

    final paint = Paint()
      ..color = Colors.white
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final paths = [
      Path()
        ..moveTo(12, 20)
        ..lineTo(12.01, 20),
      Path()
        ..moveTo(8.5, 16.429)
        ..arcToPoint(
          const Offset(15.5, 16.429),
          radius: const Radius.circular(5),
          clockwise: true,
        ),
      Path()
        ..moveTo(5, 12.859)
        ..arcToPoint(
          const Offset(10.17, 10.169),
          radius: const Radius.circular(10),
          clockwise: true,
        ),
      Path()
        ..moveTo(19, 12.859)
        ..arcToPoint(
          const Offset(16.993, 11.336),
          radius: const Radius.circular(10),
          clockwise: true,
        ),
      Path()
        ..moveTo(2, 8.82)
        ..arcToPoint(
          const Offset(6.177, 6.177),
          radius: const Radius.circular(15),
          clockwise: true,
        ),
      Path()
        ..moveTo(22, 8.82)
        ..arcToPoint(
          const Offset(10.712, 5.056),
          radius: const Radius.circular(15),
          clockwise: true,
        ),
    ];

    for (final path in paths) {
      canvas.drawPath(path, paint);
    }

    canvas.drawLine(
      const Offset(2, 2),
      const Offset(22, 22),
      paint,
    );

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
