import 'dart:convert';
import 'dart:typed_data';

class ExtractedAttachmentContent {
  const ExtractedAttachmentContent({
    required this.name,
    required this.mimeType,
    required this.content,
    required this.wasTruncated,
  });

  final String name;
  final String mimeType;
  final String content;
  final bool wasTruncated;
}

class AttachmentAnalysisException implements Exception {
  const AttachmentAnalysisException(this.message);

  final String message;

  @override
  String toString() => message;
}

class AttachmentAnalysisService {
  AttachmentAnalysisService._();

  static const int maxInputBytes = 2 * 1024 * 1024;
  static const int maxExtractedCharacters = 100000;

  static const Map<String, String> _textMimeTypes = {
    'txt': 'text/plain',
    'log': 'text/plain',
    'ini': 'text/plain',
    'yaml': 'text/plain',
    'yml': 'text/plain',
    'md': 'text/markdown',
    'markdown': 'text/markdown',
    'csv': 'text/csv',
    'json': 'application/json',
    'html': 'text/html',
    'htm': 'text/html',
    'xml': 'text/xml',
    'rtf': 'application/rtf',
  };

  static bool isSupportedTextExtension(String extension) {
    return _textMimeTypes.containsKey(
      extension.replaceFirst('.', '').toLowerCase(),
    );
  }

  static Future<ExtractedAttachmentContent> extractText({
    required String name,
    required Uint8List bytes,
  }) async {
    final extension = _extensionOf(name);
    final mimeType = _textMimeTypes[extension];

    if (mimeType == null) {
      throw AttachmentAnalysisException(
        'TIVA cannot extract text from this file format yet: $extension.',
      );
    }

    if (bytes.isEmpty) {
      throw const AttachmentAnalysisException(
        'The selected file is empty.',
      );
    }

    if (bytes.length > maxInputBytes) {
      throw AttachmentAnalysisException(
        'This text file is larger than the current '
        '${maxInputBytes ~/ (1024 * 1024)} MB extraction limit.',
      );
    }

    late String decoded;

    try {
      decoded = utf8.decode(bytes, allowMalformed: false);
    } on FormatException {
      throw const AttachmentAnalysisException(
        'TIVA could not read this file as valid UTF-8 text.',
      );
    }

    // Remove a UTF-8 byte-order mark when present.
    if (decoded.startsWith('\uFEFF')) {
      decoded = decoded.substring(1);
    }

    // Normalize line endings without changing the document's content.
    decoded = decoded.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

    if (decoded.trim().isEmpty) {
      throw const AttachmentAnalysisException(
        'No readable text was found in this file.',
      );
    }

    final wasTruncated = decoded.length > maxExtractedCharacters;
    final content = wasTruncated
        ? decoded.substring(0, maxExtractedCharacters)
        : decoded;

    return ExtractedAttachmentContent(
      name: name,
      mimeType: mimeType,
      content: content,
      wasTruncated: wasTruncated,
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
