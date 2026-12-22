import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'attachment_analysis_service.dart';

class OfficeZipValidator {
  OfficeZipValidator._();

  static const int maxInputBytes = 2 * 1024 * 1024;
  static const int maxEntryBytes = 1024 * 1024;
  static const int maxTotalUncompressedBytes = 4 * 1024 * 1024;
  static const int maxEntries = 256;

  static const int _localSignature = 0x04034b50;
  static const int _descriptorSignature = 0x08074b50;

  static void validate(Uint8List bytes) {
    if (bytes.isEmpty || bytes.length > maxInputBytes) {
      throw const AttachmentAnalysisException(
        'This Office document is empty or exceeds the 2 MB limit.',
      );
    }

    try {
      _validateArchive(bytes);
    } on AttachmentAnalysisException {
      rethrow;
    } catch (_) {
      throw const AttachmentAnalysisException(
        'TIVA could not safely validate this Office document.',
      );
    }
  }

  static void _validateArchive(Uint8List bytes) {
    final directory = ZipDirectory();
    final input = InputMemoryStream(bytes);

    final paths = <String>{};
    final regions = <_LocalRegion>[];

    var count = 0;
    var totalUncompressed = 0;

    for (final header in directory.headers(
      input,
      verify: true,
      files: false,
    )) {
      count++;

      if (count > maxEntries) {
        _reject('This Office document contains too many internal files.');
      }

      final compressed = header.compressedSize;
      final uncompressed = header.uncompressedSize;

      if (compressed < 0 ||
          uncompressed < 0 ||
          compressed > maxInputBytes ||
          uncompressed > maxEntryBytes) {
        _reject('An Office document component exceeds the extraction limit.');
      }

      totalUncompressed += uncompressed;

      if (totalUncompressed > maxTotalUncompressedBytes) {
        _reject('The expanded Office document exceeds the 4 MB safety limit.');
      }

      // Only STORE and DEFLATE are supported by this extraction pipeline.
      if (header.compressionMethod != 0 &&
          header.compressionMethod != 8) {
        _reject('This Office document uses an unsupported compression method.');
      }

      if (header.compressionMethod == 0 &&
          compressed != uncompressed) {
        _reject('An uncompressed Office document component has invalid sizes.');
      }

      // Permit only UTF-8 names, data descriptors and DEFLATE options.
      const allowedFlags = 0x0800 | 0x0008 | 0x0006;

      if ((header.generalPurposeBitFlag & ~allowedFlags) != 0 ||
          (header.compressionMethod != 8 &&
              (header.generalPurposeBitFlag & 0x0006) != 0)) {
        _reject('This Office document uses unsupported ZIP features.');
      }

      // Reject encryption, symbolic links and special Unix file types.
      final operatingSystem = (header.versionMadeBy >> 8) & 0xff;
      final unixMode = (header.externalFileAttributes >> 16) & 0xffff;
      final unixFileType = unixMode & 0xf000;

      if (operatingSystem == 3 &&
          unixFileType != 0 &&
          unixFileType != 0x8000 &&
          unixFileType != 0x4000) {
        _reject('This Office document contains an unsupported file type.');
      }

      final path = header.filename;
      final pathParts = path.split('/');
      final hasEmptyInternalComponent = pathParts
          .asMap()
          .entries
          .any(
            (entry) =>
                entry.value.isEmpty &&
                entry.key != pathParts.length - 1,
          );


      if (path.isEmpty ||
          hasEmptyInternalComponent ||
          path.codeUnits.any((unit) => unit > 0x7f) ||
          path.contains('\\') ||
          path.contains('\u0000') ||
          path.contains(':') ||
          path.startsWith('/') ||
          path.split('/').any(
            (part) => part == '.' || part == '..',
          )) {
        _reject('This Office document contains an unsafe internal file path.');
      }

      final normalizedPath = path.toLowerCase();

      if (!paths.add(normalizedPath)) {
        _reject('This Office document contains duplicate internal filenames.');
      }

      if (header.diskNumberStart != 0) {
        _reject('Multi-disk Office archives are not supported.');
      }

      final localOffset = header.localHeaderOffset;

      if (localOffset < 0 ||
          localOffset > directory.centralDirectoryOffset) {
        _reject('This Office document contains an invalid internal file offset.');
      }

      final regionEnd = _validateLocalHeader(
        bytes: bytes,
        centralOffset: directory.centralDirectoryOffset,
        localOffset: localOffset,
        expectedName: path,
        expectedFlags: header.generalPurposeBitFlag,
        expectedMethod: header.compressionMethod,
        expectedCrc: header.crc32,
        expectedCompressed: compressed,
        expectedUncompressed: uncompressed,
      );

      regions.add(
        _LocalRegion(
          start: localOffset,
          end: regionEnd,
        ),
      );
    }

    if (count == 0 || count != directory.totalCentralDirectoryEntries) {
      _reject('This Office document has an invalid ZIP directory.');
    }

    if (directory.numberOfThisDisk != 0 ||
        directory.diskWithTheStartOfTheCentralDirectory != 0 ||
        directory.totalCentralDirectoryEntriesOnThisDisk != count) {
      _reject('Multi-disk or inconsistent ZIP archives are not supported.');
    }

    regions.sort((a, b) => a.start.compareTo(b.start));

    for (var i = 0; i < regions.length; i++) {
      final current = regions[i];

      if (current.end > directory.centralDirectoryOffset) {
        _reject('An Office document component overlaps its ZIP directory.');
      }

      if (i + 1 < regions.length &&
          current.end > regions[i + 1].start) {
        _reject('Office document components overlap inside the ZIP archive.');
      }
    }
  }

  static int _validateLocalHeader({
    required Uint8List bytes,
    required int centralOffset,
    required int localOffset,
    required String expectedName,
    required int expectedFlags,
    required int expectedMethod,
    required int expectedCrc,
    required int expectedCompressed,
    required int expectedUncompressed,
  }) {
    _requireRange(bytes, localOffset, 30, centralOffset);

    final data = ByteData.sublistView(bytes);

    if (data.getUint32(localOffset, Endian.little) != _localSignature) {
      _reject('An Office document contains a damaged local ZIP header.');
    }

    final flags = data.getUint16(localOffset + 6, Endian.little);
    final method = data.getUint16(localOffset + 8, Endian.little);
    final localCrc = data.getUint32(localOffset + 14, Endian.little);
    final localCompressed = data.getUint32(localOffset + 18, Endian.little);
    final localUncompressed = data.getUint32(localOffset + 22, Endian.little);
    final nameLength = data.getUint16(localOffset + 26, Endian.little);
    final extraLength = data.getUint16(localOffset + 28, Endian.little);

    if (flags != expectedFlags || method != expectedMethod) {
      _reject('Local and central ZIP headers do not agree.');
    }

    final variableStart = localOffset + 30;
    final variableLength = nameLength + extraLength;

    _requireRange(bytes, variableStart, variableLength, centralOffset);

    final localNameBytes = bytes.sublist(
      variableStart,
      variableStart + nameLength,
    );

    final localName = utf8.decode(
      localNameBytes,
      allowMalformed: false,
    );

    if (localName != expectedName ||
        localNameBytes.any((byte) => byte > 0x7f)) {
      _reject('Local and central ZIP filenames do not agree.');
    }

    final extraStart = variableStart + nameLength;
    final extra = bytes.sublist(extraStart, extraStart + extraLength);

    final zip64 = _readLocalZip64(
      extra,
      needUncompressed: localUncompressed == 0xffffffff,
      needCompressed: localCompressed == 0xffffffff,
    );

    final hasDescriptor = (flags & 0x0008) != 0;

    if (hasDescriptor) {
      if (!_validDeferredValue(localCrc, expectedCrc) ||
          !_validDeferredSize(
            localCompressed,
            expectedCompressed,
            zip64?.compressed,
          ) ||
          !_validDeferredSize(
            localUncompressed,
            expectedUncompressed,
            zip64?.uncompressed,
          )) {
        _reject('Local ZIP sizes do not agree with the central directory.');
      }
    } else {
      final resolvedCompressed = localCompressed == 0xffffffff
          ? zip64?.compressed
          : localCompressed;

      final resolvedUncompressed = localUncompressed == 0xffffffff
          ? zip64?.uncompressed
          : localUncompressed;

      if (localCrc != expectedCrc ||
          resolvedCompressed != expectedCompressed ||
          resolvedUncompressed != expectedUncompressed) {
        _reject('Local ZIP sizes or checksum do not match the central directory.');
      }
    }

    final dataStart = extraStart + extraLength;

    if (expectedCompressed > centralOffset - dataStart) {
      _reject('An Office document component is truncated or overlaps its directory.');
    }

    final dataEnd = dataStart + expectedCompressed;

    if (!hasDescriptor) {
      return dataEnd;
    }

    final usesZip64Descriptor =
        localCompressed == 0xffffffff ||
        localUncompressed == 0xffffffff;
    final descriptorLength = usesZip64Descriptor ? 20 : 12;

    _requireRange(bytes, dataEnd, descriptorLength, centralOffset);

    final descriptorEnd = _validateDescriptor(
      data: data,
      offset: dataEnd,
      limit: centralOffset,
      zip64: usesZip64Descriptor,
      expectedCrc: expectedCrc,
      expectedCompressed: expectedCompressed,
      expectedUncompressed: expectedUncompressed,
    );

    return descriptorEnd;
  }

  static int _validateDescriptor({
    required ByteData data,
    required int offset,
    required int limit,
    required bool zip64,
    required int expectedCrc,
    required int expectedCompressed,
    required int expectedUncompressed,
  }) {
    final sizeWidth = zip64 ? 8 : 4;
    final bodyLength = 4 + sizeWidth * 2;

    bool matches(int start) {
      if (start < offset || start > limit || bodyLength > limit - start) {
        return false;
      }

      final crc = data.getUint32(start, Endian.little);

      final compressed = zip64
          ? data.getUint64(start + 4, Endian.little)
          : data.getUint32(start + 4, Endian.little);

      final uncompressed = zip64
          ? data.getUint64(start + 12, Endian.little)
          : data.getUint32(start + 8, Endian.little);

      return crc == expectedCrc &&
          compressed == expectedCompressed &&
          uncompressed == expectedUncompressed;
    }

    if (offset <= limit - 4 &&
        data.getUint32(offset, Endian.little) == _descriptorSignature &&
        matches(offset + 4)) {
      return offset + 4 + bodyLength;
    }

    if (matches(offset)) {
      return offset + bodyLength;
    }

    _reject('An Office document contains an invalid ZIP data descriptor.');
  }

  static _LocalZip64? _readLocalZip64(
    Uint8List extra, {
    required bool needUncompressed,
    required bool needCompressed,
  }) {
    var offset = 0;
    int? uncompressed;
    int? compressed;
    var foundZip64 = false;

    while (offset < extra.length) {
      if (extra.length - offset < 4) {
        _reject('An Office document contains a malformed ZIP extra field.');
      }

      final data = ByteData.sublistView(extra);
      final id = data.getUint16(offset, Endian.little);
      final length = data.getUint16(offset + 2, Endian.little);
      offset += 4;

      if (length > extra.length - offset) {
        _reject('An Office document contains a truncated ZIP extra field.');
      }

      if (id == 0x0001) {
        if (foundZip64) {
          _reject('An Office document contains duplicate ZIP64 fields.');
        }

        foundZip64 = true;

        final zipData = ByteData.sublistView(extra);
        var position = offset;
        final end = offset + length;

        if (needUncompressed) {
          if (end - position < 8) {
            _reject('An Office document has an incomplete ZIP64 size.');
          }
          uncompressed = zipData.getUint64(position, Endian.little);
          position += 8;
        }

        if (needCompressed) {
          if (end - position < 8) {
            _reject('An Office document has an incomplete ZIP64 size.');
          }
          compressed = zipData.getUint64(position, Endian.little);
          position += 8;
        }

        if ((uncompressed != null && uncompressed > maxEntryBytes) ||
            (compressed != null && compressed > maxInputBytes)) {
          _reject('An Office document contains oversized ZIP64 values.');
        }
      }

      offset += length;
    }

    if (!foundZip64) {
      if (needUncompressed || needCompressed) {
        _reject('An Office document is missing a required ZIP64 field.');
      }
      return null;
    }

    return _LocalZip64(
      uncompressed: uncompressed,
      compressed: compressed,
    );
  }

  static bool _validDeferredValue(int local, int expected) =>
      local == 0 || local == expected;

  static bool _validDeferredSize(
    int local,
    int expected,
    int? zip64Value,
  ) {
    if (local == 0 || local == expected) {
      return true;
    }

    if (local == 0xffffffff) {
      return zip64Value == null ||
          zip64Value == 0 ||
          zip64Value == expected;
    }

    return false;
  }

  static void _requireRange(
    Uint8List bytes,
    int offset,
    int length,
    int limit,
  ) {
    if (offset < 0 ||
        length < 0 ||
        offset > limit ||
        length > limit - offset ||
        limit > bytes.length) {
      _reject('An Office document contains an invalid ZIP data range.');
    }
  }

  static Never _reject(String message) {
    throw AttachmentAnalysisException(message);
  }
}

class _LocalZip64 {
  const _LocalZip64({
    this.uncompressed,
    this.compressed,
  });

  final int? uncompressed;
  final int? compressed;
}

class _LocalRegion {
  const _LocalRegion({
    required this.start,
    required this.end,
  });

  final int start;
  final int end;
}
