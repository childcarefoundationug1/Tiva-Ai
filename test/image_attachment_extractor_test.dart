import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:tiva_ai/services/attachment_analysis_service.dart';
import 'package:tiva_ai/services/image_attachment_extractor.dart';

void main() {
  group('ImageAttachmentExtractor', () {
    test('recognizes supported image extensions', () {
      for (final extension in [
        'jpg', 'jpeg', 'png', 'webp', 'gif', 'bmp', 'tif', 'tiff',
      ]) {
        expect(
          ImageAttachmentExtractor.isSupportedExtension(extension),
          isTrue,
          reason: '$extension should be supported',
        );
      }
    });

    test('rejects unsupported extensions', () {
      expect(
        ImageAttachmentExtractor.isSupportedExtension('pdf'),
        isFalse,
      );
    });

    test('extracts a PNG image as a representative PNG frame', () async {
      final image = img.Image(width: 120, height: 80);
      final bytes = Uint8List.fromList(img.encodePng(image));

      final frames =
          await ImageAttachmentExtractor.extractImageFrames(
        name: 'sample.png',
        bytes: bytes,
      );

      expect(frames, hasLength(1));
      expect(frames.first.name, 'sample.png');
      expect(frames.first.frameIndex, 0);
      expect(frames.first.totalFrames, 1);
      expect(frames.first.mimeType, 'image/png');
      expect(frames.first.width, 120);
      expect(frames.first.height, 80);

      final decoded = img.decodePng(frames.first.bytes);
      expect(decoded, isNotNull);
      expect(decoded!.width, 120);
      expect(decoded.height, 80);
    });

    test('converts JPEG input into PNG output', () async {
      final image = img.Image(width: 100, height: 60);
      final bytes = Uint8List.fromList(img.encodeJpg(image));

      final frames =
          await ImageAttachmentExtractor.extractImageFrames(
        name: 'sample.jpg',
        bytes: bytes,
      );

      expect(frames, hasLength(1));
      expect(frames.first.mimeType, 'image/png');
      expect(img.decodePng(frames.first.bytes), isNotNull);
    });

    test('resizes oversized dimensions while preserving aspect ratio',
        () async {
      final image = img.Image(width: 1600, height: 800);
      final bytes = Uint8List.fromList(img.encodePng(image));

      final frames =
          await ImageAttachmentExtractor.extractImageFrames(
        name: 'large.png',
        bytes: bytes,
      );

      expect(frames, hasLength(1));
      expect(frames.first.width, 1280);
      expect(frames.first.height, 640);
    });

    test('extracts representative frames from an animated GIF',
        () async {
      final encoder = img.GifEncoder();

      for (var index = 0; index < 5; index++) {
        final frame = img.Image(width: 32, height: 24);
        frame.clear(img.ColorRgb8(
          index * 40,
          100,
          200 - index * 30,
        ));
        encoder.addFrame(frame, duration: 10);
      }

      final encoded = encoder.finish();
      expect(encoded, isNotNull);

      final frames =
          await ImageAttachmentExtractor.extractImageFrames(
        name: 'animation.gif',
        bytes: Uint8List.fromList(encoded!),
      );

      expect(frames, hasLength(3));
      expect(
        frames.map((frame) => frame.frameIndex).toList(),
        [0, 2, 4],
      );

      for (final frame in frames) {
        expect(frame.totalFrames, 5);
        expect(frame.mimeType, 'image/png');
        expect(frame.width, 32);
        expect(frame.height, 24);
        expect(img.decodePng(frame.bytes), isNotNull);
      }
    });

    test('rejects an empty image', () async {
      await expectLater(
        ImageAttachmentExtractor.extractImageFrames(
          name: 'empty.png',
          bytes: Uint8List(0),
        ),
        throwsA(isA<AttachmentAnalysisException>()),
      );
    });

    test('rejects images exceeding the input limit', () async {
      await expectLater(
        ImageAttachmentExtractor.extractImageFrames(
          name: 'large.png',
          bytes: Uint8List(
            ImageAttachmentExtractor.maxInputBytes + 1,
          ),
        ),
        throwsA(isA<AttachmentAnalysisException>()),
      );
    });

    test('rejects damaged image data', () async {
      await expectLater(
        ImageAttachmentExtractor.extractImageFrames(
          name: 'damaged.png',
          bytes: Uint8List.fromList([1, 2, 3, 4, 5, 6]),
        ),
        throwsA(isA<AttachmentAnalysisException>()),
      );
    });

    test('rejects unsupported file formats', () async {
      await expectLater(
        ImageAttachmentExtractor.extractImageFrames(
          name: 'document.pdf',
          bytes: Uint8List.fromList([1, 2, 3]),
        ),
        throwsA(isA<AttachmentAnalysisException>()),
      );
    });
  });
}
