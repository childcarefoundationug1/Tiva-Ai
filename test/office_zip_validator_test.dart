import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';

import '../lib/services/office_zip_validator.dart';
import '../lib/services/attachment_analysis_service.dart';

void main() {
  group('OfficeZipValidator', () {
    test('accepts a valid DOCX-style ZIP archive', () {
      final bytes = _createZip({
        '[Content_Types].xml': '<Types/>',
        'word/document.xml': '<document><body>Hello TIVA</body></document>',
      });

      expect(
        () => OfficeZipValidator.validate(bytes),
        returnsNormally,
      );
    });

    test('accepts a valid archive containing multiple files', () {
      final bytes = _createZip({
        'xl/workbook.xml': '<workbook/>',
        'xl/worksheets/sheet1.xml': '<worksheet/>',
        'xl/sharedStrings.xml': '<sst/>',
      });

      expect(
        () => OfficeZipValidator.validate(bytes),
        returnsNormally,
      );
    });

    test('accepts a streamed ZIP entry with a data descriptor', () {
      final payload = Uint8List.fromList(
        utf8.encode('<document>Streamed TIVA</document>'),
      );

      final archive = Archive()
        ..add(
          ArchiveFile.stream(
            'word/document.xml',
            InputMemoryStream(payload),
          ),
        );

      final bytes = ZipEncoder(streamed: true).encodeBytes(archive);
      final centralOffset = _findSignature(bytes, 0x02014b50);
      final localFlags = bytes[6] | (bytes[7] << 8);
      final centralFlags =
          bytes[centralOffset + 8] | (bytes[centralOffset + 9] << 8);

      expect(localFlags & 0x0008, isNot(0));
      expect(centralFlags & 0x0008, isNot(0));
      expect(
        () => OfficeZipValidator.validate(bytes),
        returnsNormally,
      );
    });

    test('rejects a streamed ZIP entry with a corrupted descriptor CRC', () {
      final payload = Uint8List.fromList(
        utf8.encode('<document>Corrupted descriptor</document>'),
      );

      final archive = Archive()
        ..add(
          ArchiveFile.stream(
            'word/document.xml',
            InputMemoryStream(payload),
          ),
        );

      final bytes = ZipEncoder(streamed: true).encodeBytes(archive);
      final corrupted = _corruptDescriptorCrc(bytes);

      expect(
        () => OfficeZipValidator.validate(corrupted),
        throwsA(isA<AttachmentAnalysisException>()),
      );
    });

    test('rejects a streamed ZIP entry with a corrupted descriptor size', () {
      final payload = Uint8List.fromList(
        utf8.encode('<document>Corrupted size</document>'),
      );

      final archive = Archive()
        ..add(
          ArchiveFile.stream(
            'word/document.xml',
            InputMemoryStream(payload),
          ),
        );

      final bytes = ZipEncoder(streamed: true).encodeBytes(archive);
      final corrupted = _corruptDescriptorCompressedSize(bytes);

      expect(
        () => OfficeZipValidator.validate(corrupted),
        throwsA(isA<AttachmentAnalysisException>()),
      );
    });

    test('rejects a streamed ZIP entry with a corrupted uncompressed size', () {
      final payload = Uint8List.fromList(
        utf8.encode('<document>Corrupted uncompressed size</document>'),
      );

      final archive = Archive()
        ..add(
          ArchiveFile.stream(
            'word/document.xml',
            InputMemoryStream(payload),
          ),
        );

      final bytes = ZipEncoder(streamed: true).encodeBytes(archive);
      final corrupted = _corruptDescriptorUncompressedSize(bytes);

      expect(
        () => OfficeZipValidator.validate(corrupted),
        throwsA(isA<AttachmentAnalysisException>()),
      );
    });

    test('rejects a streamed ZIP entry with a truncated descriptor', () {
      final payload = Uint8List.fromList(
        utf8.encode('<document>Truncated descriptor</document>'),
      );

      final archive = Archive()
        ..add(
          ArchiveFile.stream(
            'word/document.xml',
            InputMemoryStream(payload),
          ),
        );

      final bytes = ZipEncoder(streamed: true).encodeBytes(archive);
      final truncated = _truncateSignedDescriptor(bytes);

      expect(
        () => OfficeZipValidator.validate(truncated),
        throwsA(isA<AttachmentAnalysisException>()),
      );
    });

    test('accepts a 32-bit descriptor when a ZIP64 extra field is present', () {
      final payload = Uint8List.fromList(
        utf8.encode('<document>ZIP64 extra field</document>'),
      );

      final archive = Archive()
        ..add(
          ArchiveFile.stream(
            'word/document.xml',
            InputMemoryStream(payload),
          ),
        );

      final streamedBytes = ZipEncoder(streamed: true).encodeBytes(archive);
      final bytes = _insertEmptyZip64Extra(streamedBytes);

      expect(
        () => OfficeZipValidator.validate(bytes),
        returnsNormally,
      );
    });

    test('accepts an unsigned ZIP data descriptor', () {
      final payload = Uint8List.fromList(
        utf8.encode('<document>Unsigned descriptor</document>'),
      );

      final archive = Archive()
        ..add(
          ArchiveFile.stream(
            'word/document.xml',
            InputMemoryStream(payload),
          ),
        );

      final signedBytes = ZipEncoder(streamed: true).encodeBytes(archive);
      final bytes = _removeDescriptorSignature(signedBytes);

      expect(
        () => OfficeZipValidator.validate(bytes),
        returnsNormally,
      );
    });

    test('rejects empty input', () {
      expect(
        () => OfficeZipValidator.validate(Uint8List(0)),
        throwsA(isA<AttachmentAnalysisException>()),
      );
    });

    test('rejects input exceeding 2 MB', () {
      expect(
        () => OfficeZipValidator.validate(
          Uint8List(2 * 1024 * 1024 + 1),
        ),
        throwsA(isA<AttachmentAnalysisException>()),
      );
    });

    test('rejects damaged local ZIP signatures', () {
      final bytes = _createZip({
        'word/document.xml': '<document/>',
      });

      bytes[0] = 0;

      expect(
        () => OfficeZipValidator.validate(bytes),
        throwsA(isA<AttachmentAnalysisException>()),
      );
    });

    test('rejects encrypted ZIP entries', () {
      final bytes = _createZip({
        'word/document.xml': '<document/>',
      });

      final centralOffset = _findSignature(bytes, 0x02014b50);

      bytes[6] |= 0x01;
      bytes[centralOffset + 8] |= 0x01;

      expect(
        () => OfficeZipValidator.validate(bytes),
        throwsA(isA<AttachmentAnalysisException>()),
      );
    });

    test('rejects directory traversal paths', () {
      final bytes = _createZip({
        '../outside.txt': 'unsafe',
      });

      expect(
        () => OfficeZipValidator.validate(bytes),
        throwsA(isA<AttachmentAnalysisException>()),
      );
    });

    test('rejects absolute internal paths', () {
      final bytes = _createZip({
        '/outside.txt': 'unsafe',
      });

      expect(
        () => OfficeZipValidator.validate(bytes),
        throwsA(isA<AttachmentAnalysisException>()),
      );
    });

    test('rejects repeated internal path separators', () {
      final bytes = _createZip({
        'word//document.xml': '<document/>',
      });

      expect(
        () => OfficeZipValidator.validate(bytes),
        throwsA(isA<AttachmentAnalysisException>()),
      );
    });

    test('rejects duplicate filenames ignoring case', () {
      final archive = Archive()
        ..add(ArchiveFile.string('word/document.xml', '<document/>'))
        ..add(ArchiveFile.string('WORD/DOCUMENT.XML', '<document/>'));

      final bytes = ZipEncoder().encodeBytes(archive);

      expect(
        () => OfficeZipValidator.validate(bytes),
        throwsA(isA<AttachmentAnalysisException>()),
      );
    });

    test('rejects malformed ZIP input', () {
      final bytes = Uint8List.fromList(
        List<int>.generate(64, (index) => index),
      );

      expect(
        () => OfficeZipValidator.validate(bytes),
        throwsA(isA<AttachmentAnalysisException>()),
      );
    });

    test('rejects local and central filename mismatches', () {
      final bytes = _createZip({
        'word/document.xml': '<document/>',
      });

      final nameLength = bytes[26] | (bytes[27] << 8);
      final nameStart = 30;

      expect(nameLength, greaterThan(0));

      bytes[nameStart] = 0x78;

      expect(
        () => OfficeZipValidator.validate(bytes),
        throwsA(isA<AttachmentAnalysisException>()),
      );
    });
  });
}

Uint8List _createZip(Map<String, String> files) {
  final archive = Archive();

  for (final entry in files.entries) {
    archive.add(ArchiveFile.string(entry.key, entry.value));
  }

  return ZipEncoder().encodeBytes(archive);
}

Uint8List _corruptDescriptorCrc(Uint8List source) {
  final bytes = Uint8List.fromList(source);

  final centralOffset = _findSignature(bytes, 0x02014b50);
  final nameLength = bytes[26] | (bytes[27] << 8);
  final extraLength = bytes[28] | (bytes[29] << 8);

  final compressedSize =
      bytes[centralOffset + 20] |
      (bytes[centralOffset + 21] << 8) |
      (bytes[centralOffset + 22] << 16) |
      (bytes[centralOffset + 23] << 24);

  final descriptorOffset =
      30 + nameLength + extraLength + compressedSize;

  const signature = 0x08074b50;
  final actualSignature =
      bytes[descriptorOffset] |
      (bytes[descriptorOffset + 1] << 8) |
      (bytes[descriptorOffset + 2] << 16) |
      (bytes[descriptorOffset + 3] << 24);

  if (actualSignature != signature) {
    throw StateError('Expected a signed ZIP data descriptor.');
  }

  // Skip the descriptor signature and corrupt one CRC byte.
  bytes[descriptorOffset + 4] ^= 0x01;

  return bytes;
}

Uint8List _corruptDescriptorUncompressedSize(Uint8List source) {
  final bytes = Uint8List.fromList(source);
  final descriptorOffset = _signedDescriptorOffset(bytes);

  // Skip the signature, CRC, and compressed-size fields.
  bytes[descriptorOffset + 12] ^= 0x01;

  return bytes;
}

Uint8List _corruptDescriptorCompressedSize(Uint8List source) {
  final bytes = Uint8List.fromList(source);
  final descriptorOffset = _signedDescriptorOffset(bytes);

  // Skip the four-byte signature and four-byte CRC.
  bytes[descriptorOffset + 8] ^= 0x01;

  return bytes;
}

Uint8List _truncateSignedDescriptor(Uint8List source) {
  final descriptorOffset = _signedDescriptorOffset(source);

  // A signed 32-bit descriptor is 16 bytes.
  // Remove its final five bytes, leaving fewer than 12 bytes.
  final removedBytes = 5;
  final removalStart = descriptorOffset + 11;
  final removalEnd = removalStart + removedBytes;

  final result = Uint8List(source.length - removedBytes);

  result.setRange(0, removalStart, source);
  result.setRange(
    removalStart,
    result.length,
    source,
    removalEnd,
  );

  // Keep the EOCD central-directory offset consistent with the removal.
  final eocd = _findSignature(result, 0x06054b50);
  final data = ByteData.sublistView(result);
  final oldCentralOffset = data.getUint32(eocd + 16, Endian.little);

  data.setUint32(
    eocd + 16,
    oldCentralOffset - removedBytes,
    Endian.little,
  );

  return result;
}

int _signedDescriptorOffset(Uint8List bytes) {
  final centralOffset = _findSignature(bytes, 0x02014b50);

  final localNameLength = bytes[26] | (bytes[27] << 8);
  final localExtraLength = bytes[28] | (bytes[29] << 8);

  final compressedSize =
      bytes[centralOffset + 20] |
      (bytes[centralOffset + 21] << 8) |
      (bytes[centralOffset + 22] << 16) |
      (bytes[centralOffset + 23] << 24);

  final offset =
      30 + localNameLength + localExtraLength + compressedSize;

  final signature =
      bytes[offset] |
      (bytes[offset + 1] << 8) |
      (bytes[offset + 2] << 16) |
      (bytes[offset + 3] << 24);

  if (signature != 0x08074b50) {
    throw StateError('Expected a signed ZIP data descriptor.');
  }

  return offset;
}

Uint8List _insertEmptyZip64Extra(Uint8List source) {
  final bytes = Uint8List.fromList(source);

  final localNameLength = bytes[26] | (bytes[27] << 8);
  final localExtraLength = bytes[28] | (bytes[29] << 8);
  final insertionOffset = 30 + localNameLength + localExtraLength;

  // ZIP64 extra field: header ID 0x0001, data size 0.
  const zip64Extra = <int>[0x01, 0x00, 0x00, 0x00];

  final result = Uint8List(bytes.length + zip64Extra.length);

  result.setRange(0, insertionOffset, bytes);
  result.setRange(insertionOffset, insertionOffset + 4, zip64Extra);
  result.setRange(
    insertionOffset + 4,
    result.length,
    bytes,
    insertionOffset,
  );

  final resultData = ByteData.sublistView(result);
  resultData.setUint16(28, localExtraLength + 4, Endian.little);

  final eocd = _findSignature(result, 0x06054b50);
  final oldCentralOffset = resultData.getUint32(eocd + 16, Endian.little);

  resultData.setUint32(
    eocd + 16,
    oldCentralOffset + 4,
    Endian.little,
  );

  return result;
}

Uint8List _removeDescriptorSignature(Uint8List source) {
  final bytes = Uint8List.fromList(source);

  final centralOffset = _findSignature(bytes, 0x02014b50);
  final localNameLength = bytes[26] | (bytes[27] << 8);
  final localExtraLength = bytes[28] | (bytes[29] << 8);
  final compressedSize =
      bytes[centralOffset + 20] |
      (bytes[centralOffset + 21] << 8) |
      (bytes[centralOffset + 22] << 16) |
      (bytes[centralOffset + 23] << 24);

  final descriptorOffset =
      30 + localNameLength + localExtraLength + compressedSize;

  const signature = 0x08074b50;
  final actualSignature =
      bytes[descriptorOffset] |
      (bytes[descriptorOffset + 1] << 8) |
      (bytes[descriptorOffset + 2] << 16) |
      (bytes[descriptorOffset + 3] << 24);

  if (actualSignature != signature) {
    throw StateError('Expected a signed ZIP data descriptor.');
  }

  final result = Uint8List(bytes.length - 4);

  result.setRange(0, descriptorOffset, bytes);
  result.setRange(
    descriptorOffset,
    result.length,
    bytes,
    descriptorOffset + 4,
  );

  final eocd = _findSignature(result, 0x06054b50);
  final data = ByteData.sublistView(result);
  final oldCentralOffset = data.getUint32(eocd + 16, Endian.little);

  data.setUint32(
    eocd + 16,
    oldCentralOffset - 4,
    Endian.little,
  );

  return result;
}

int _findSignature(Uint8List bytes, int signature) {
  for (var i = 0; i <= bytes.length - 4; i++) {
    final value = bytes[i] |
        (bytes[i + 1] << 8) |
        (bytes[i + 2] << 16) |
        (bytes[i + 3] << 24);

    if (value == signature) {
      return i;
    }
  }

  throw StateError('ZIP signature not found.');
}
