import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tiva_ai/services/attachment_analysis_service.dart';

void main() {
  group('AttachmentAnalysisService', () {
    test('recognizes supported text extensions', () {
      expect(
        AttachmentAnalysisService.isSupportedTextExtension('txt'),
        isTrue,
      );
      expect(
        AttachmentAnalysisService.isSupportedTextExtension('.PDF'),
        isFalse,
      );
      expect(
        AttachmentAnalysisService.isSupportedTextExtension('.CSV'),
        isTrue,
      );
      expect(
        AttachmentAnalysisService.isSupportedTextExtension('docx'),
        isFalse,
      );
    });

    test('extracts UTF-8 text and detects MIME type', () async {
      final result = await AttachmentAnalysisService.extractText(
        name: 'notes.TXT',
        bytes: Uint8List.fromList(utf8.encode('Hello TIVA')),
      );

      expect(result.name, 'notes.TXT');
      expect(result.mimeType, 'text/plain');
      expect(result.content, 'Hello TIVA');
      expect(result.wasTruncated, isFalse);
    });

    test('removes UTF-8 BOM', () async {
      final bytes = Uint8List.fromList([
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode('TIVA document'),
      ]);

      final result = await AttachmentAnalysisService.extractText(
        name: 'document.md',
        bytes: bytes,
      );

      expect(result.content, 'TIVA document');
      expect(result.mimeType, 'text/markdown');
    });

    test('normalizes line endings', () async {
      final result = await AttachmentAnalysisService.extractText(
        name: 'notes.txt',
        bytes: Uint8List.fromList(
          utf8.encode('First\r\nSecond\rThird'),
        ),
      );

      expect(result.content, 'First\nSecond\nThird');
    });

    test('rejects unsupported file formats', () async {
      expect(
        () => AttachmentAnalysisService.extractText(
          name: 'report.pdf',
          bytes: Uint8List.fromList(utf8.encode('not a PDF')),
        ),
        throwsA(isA<AttachmentAnalysisException>()),
      );
    });

    test('rejects empty files', () async {
      expect(
        () => AttachmentAnalysisService.extractText(
          name: 'empty.txt',
          bytes: Uint8List(0),
        ),
        throwsA(isA<AttachmentAnalysisException>()),
      );
    });

    test('rejects malformed UTF-8', () async {
      expect(
        () => AttachmentAnalysisService.extractText(
          name: 'invalid.txt',
          bytes: Uint8List.fromList([0xC3, 0x28]),
        ),
        throwsA(isA<AttachmentAnalysisException>()),
      );
    });

    test('rejects files above the input-size limit', () async {
      final bytes = Uint8List(
        AttachmentAnalysisService.maxInputBytes + 1,
      );

      expect(
        () => AttachmentAnalysisService.extractText(
          name: 'large.txt',
          bytes: bytes,
        ),
        throwsA(isA<AttachmentAnalysisException>()),
      );
    });

    test('truncates extracted text at the configured limit', () async {
      final source = 'A' *
          (AttachmentAnalysisService.maxExtractedCharacters + 1);

      final result = await AttachmentAnalysisService.extractText(
        name: 'long.txt',
        bytes: Uint8List.fromList(utf8.encode(source)),
      );

      expect(
        result.content.length,
        AttachmentAnalysisService.maxExtractedCharacters,
      );
      expect(result.wasTruncated, isTrue);
    });

    test('rejects whitespace-only content', () async {
      expect(
        () => AttachmentAnalysisService.extractText(
          name: 'blank.txt',
          bytes: Uint8List.fromList(utf8.encode(' \n\t  ')),
        ),
        throwsA(isA<AttachmentAnalysisException>()),
      );
    });
  });
}
