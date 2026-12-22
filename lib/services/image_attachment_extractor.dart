import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'package:image/image.dart' as img;

import 'attachment_analysis_service.dart';

class ExtractedImageFrame {
  const ExtractedImageFrame({
    required this.name,
    required this.frameIndex,
    required this.totalFrames,
    required this.mimeType,
    required this.bytes,
    required this.width,
    required this.height,
  });

  final String name;
  final int frameIndex;
  final int totalFrames;
  final String mimeType;
  final Uint8List bytes;
  final int width;
  final int height;
}

class ImageAttachmentExtractor {
  ImageAttachmentExtractor._();

  static const int maxInputBytes = 2 * 1024 * 1024;
  static const int maxPixels = 8 * 1000 * 1000;
  static const int maxDimension = 1280;
  static const int maxFrames = 3;
  static const int maxOutputBytes = 5 * 1024 * 1024;
  static const int maxTotalOutputBytes = 5 * 1024 * 1024;

  static const Set<String> supportedExtensions = {
    'jpg',
    'jpeg',
    'png',
    'webp',
    'gif',
    'bmp',
    'tif',
    'tiff',
  };

  static bool isSupportedExtension(String extension) {
    return supportedExtensions.contains(
      extension.replaceFirst('.', '').toLowerCase(),
    );
  }

  static Future<List<ExtractedImageFrame>> extractImageFrames({
    required String name,
    required Uint8List bytes,
  }) async {
    final result = await compute<Map<String, Object?>, Map<String, Object?>>(
      _extractImageFramesInBackground,
      <String, Object?>{'name': name, 'bytes': bytes},
    );

    final error = result['error'];

    if (error is String) {
      throw AttachmentAnalysisException(error);
    }

    final rawFrames = result['frames'];

    if (rawFrames is! List) {
      throw const AttachmentAnalysisException(
        'TIVA could not extract readable image frames.',
      );
    }

    return rawFrames
        .map((rawFrame) {
          if (rawFrame is! Map) {
            throw const AttachmentAnalysisException(
              'TIVA could not read an extracted image frame.',
            );
          }

          final frameBytes = rawFrame['bytes'];

          if (frameBytes is! Uint8List) {
            throw const AttachmentAnalysisException(
              'TIVA could not read the extracted image data.',
            );
          }

          return ExtractedImageFrame(
            name: rawFrame['name'] as String,
            frameIndex: rawFrame['frameIndex'] as int,
            totalFrames: rawFrame['totalFrames'] as int,
            mimeType: rawFrame['mimeType'] as String,
            bytes: frameBytes,
            width: rawFrame['width'] as int,
            height: rawFrame['height'] as int,
          );
        })
        .toList(growable: false);
  }

  static Map<String, Object?> _extractImageFramesSync({
    required String name,
    required Uint8List bytes,
  }) {
    final extension = _extensionOf(name);

    if (!isSupportedExtension(extension)) {
      throw AttachmentAnalysisException(
        'TIVA does not support this image format: $extension.',
      );
    }

    if (bytes.isEmpty) {
      throw const AttachmentAnalysisException('The selected image is empty.');
    }

    if (bytes.length > maxInputBytes) {
      throw const AttachmentAnalysisException(
        'This image exceeds the 2 MB extraction limit.',
      );
    }

    try {
      final decoder = _createDecoder(extension);

      if (decoder == null) {
        throw const AttachmentAnalysisException(
          'TIVA could not identify this image format.',
        );
      }

      final info = decoder.startDecode(bytes);

      if (info == null) {
        throw const AttachmentAnalysisException(
          'TIVA could not decode this image. The file may be damaged.',
        );
      }

      final totalFrames = decoder.numFrames();

      if (totalFrames <= 0) {
        throw const AttachmentAnalysisException(
          'No readable image frames were found.',
        );
      }

      final indexes = _representativeFrameIndexes(totalFrames);
      final results = <Map<String, Object?>>[];
      var totalOutputBytes = 0;

      for (final frameIndex in indexes) {
        final decoded = decoder.decodeFrame(frameIndex);

        if (decoded == null) {
          continue;
        }

        if (decoded.width <= 0 || decoded.height <= 0) {
          continue;
        }

        final pixels = decoded.width * decoded.height;

        if (pixels > maxPixels) {
          throw const AttachmentAnalysisException(
            'This image exceeds TIVA’s safe pixel limit.',
          );
        }

        final resized = _resizeIfNeeded(decoded);
        final encoded = img.encodePng(resized);

        if (encoded.length > maxOutputBytes ||
            totalOutputBytes + encoded.length > maxTotalOutputBytes) {
          throw const AttachmentAnalysisException(
            'The extracted images exceed TIVA’s 5 MB analysis limit.',
          );
        }

        totalOutputBytes += encoded.length;

        results.add(<String, Object?>{
          'name': name,
          'frameIndex': frameIndex,
          'totalFrames': totalFrames,
          'mimeType': 'image/png',
          'bytes': Uint8List.fromList(encoded),
          'width': resized.width,
          'height': resized.height,
        });
      }

      if (results.isEmpty) {
        throw const AttachmentAnalysisException(
          'TIVA could not extract any readable image frames.',
        );
      }

      return <String, Object?>{'frames': results};
    } on AttachmentAnalysisException {
      rethrow;
    } catch (_) {
      throw const AttachmentAnalysisException(
        'TIVA encountered a problem reading this image.',
      );
    }
  }

  static img.Decoder? _createDecoder(String extension) {
    switch (extension) {
      case 'jpg':
      case 'jpeg':
        return img.JpegDecoder(maxPixels: maxPixels);

      case 'png':
        return img.PngDecoder(maxPixels: maxPixels);

      case 'webp':
        return img.WebPDecoder()..maxPixels = maxPixels;

      case 'gif':
        return img.GifDecoder()..maxPixels = maxPixels;

      case 'bmp':
        return img.BmpDecoder(maxPixels: maxPixels);

      case 'tif':
      case 'tiff':
        return img.TiffDecoder(maxPixels: maxPixels);

      default:
        return null;
    }
  }

  static List<int> _representativeFrameIndexes(int totalFrames) {
    if (totalFrames <= maxFrames) {
      return List<int>.generate(totalFrames, (index) => index);
    }

    final indexes = <int>{0, totalFrames ~/ 2, totalFrames - 1};

    return indexes.toList()..sort();
  }

  static img.Image _resizeIfNeeded(img.Image source) {
    final largestDimension = source.width > source.height
        ? source.width
        : source.height;

    if (largestDimension <= maxDimension) {
      return source;
    }

    if (source.width >= source.height) {
      return img.copyResize(
        source,
        width: maxDimension,
        interpolation: img.Interpolation.linear,
      );
    }

    return img.copyResize(
      source,
      height: maxDimension,
      interpolation: img.Interpolation.linear,
    );
  }

  static String _extensionOf(String name) {
    final filename = name.trim();
    final separator = filename.lastIndexOf('.');

    if (separator < 0 || separator == filename.length - 1) {
      return '';
    }

    return filename.substring(separator + 1).toLowerCase();
  }
}

Map<String, Object?> _extractImageFramesInBackground(
  Map<String, Object?> arguments,
) {
  try {
    final name = arguments['name'];
    final bytes = arguments['bytes'];

    if (name is! String || bytes is! Uint8List) {
      return <String, Object?>{'error': 'TIVA received invalid image data.'};
    }

    return ImageAttachmentExtractor._extractImageFramesSync(
      name: name,
      bytes: bytes,
    );
  } on AttachmentAnalysisException catch (error) {
    return <String, Object?>{'error': error.message};
  } catch (_) {
    return <String, Object?>{
      'error': 'TIVA encountered a problem reading this image.',
    };
  }
}
