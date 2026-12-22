import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:xml/xml.dart';

import 'attachment_analysis_service.dart';
import 'office_zip_validator.dart';

class ExtractedOfficeContent {
  const ExtractedOfficeContent({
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

class OfficeAttachmentExtractor {
  OfficeAttachmentExtractor._();

  static const int maxInputBytes = 2 * 1024 * 1024;
  static const int maxEntryBytes = 1024 * 1024;
  static const int maxTotalUncompressedBytes = 4 * 1024 * 1024;
  static const int maxEntries = 256;
  static const int maxXmlCharacters = 1024 * 1024;
  static const int maxExtractedCharacters = 100000;
  static const int maxSlides = 100;
  static const int maxWorksheets = 50;

  static const Map<String, String> _mimeTypes = {
    'docx':
        'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'xlsx':
        'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    'pptx':
        'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  };

  static bool isSupportedExtension(String extension) {
    final normalized = extension.replaceFirst('.', '').toLowerCase();
    return _mimeTypes.containsKey(normalized);
  }

  static Future<ExtractedOfficeContent> extract({
    required String name,
    required Uint8List bytes,
  }) async {
    final result = await compute<Map<String, Object?>, Map<String, Object?>>(
      _extractOfficeInBackground,
      <String, Object?>{
        'name': name,
        'bytes': bytes,
      },
    );

    final error = result['error'];
    if (error is String) {
      throw AttachmentAnalysisException(error);
    }

    final content = result['content'];
    final mimeType = result['mimeType'];
    final wasTruncated = result['wasTruncated'];

    if (content is! String ||
        mimeType is! String ||
        wasTruncated is! bool) {
      throw const AttachmentAnalysisException(
        'TIVA could not read this Office document.',
      );
    }

    return ExtractedOfficeContent(
      name: name,
      mimeType: mimeType,
      content: content,
      wasTruncated: wasTruncated,
    );
  }

  static Map<String, Object?> _extractSync({
    required String name,
    required Uint8List bytes,
  }) {
    final extension = _extensionOf(name);
    final mimeType = _mimeTypes[extension];

    if (mimeType == null) {
      throw const AttachmentAnalysisException(
        'This Office document format is not supported. Use DOCX, XLSX or PPTX.',
      );
    }

    if (bytes.isEmpty) {
      throw const AttachmentAnalysisException(
        'The selected Office document is empty.',
      );
    }

    if (bytes.length > maxInputBytes) {
      throw const AttachmentAnalysisException(
        'This Office document is larger than the 2 MB analysis limit.',
      );
    }

    final entries = <String, ArchiveFile>{};
    var entryCount = 0;
    var totalDeclaredBytes = 0;

    OfficeZipValidator.validate(bytes);

    final archive = ZipDecoder().decodeBytes(
      bytes,
      verify: true,
      callback: (entry) {
        entryCount++;

        if (entryCount > maxEntries) {
          throw const AttachmentAnalysisException(
            'This Office document contains too many compressed entries.',
          );
        }

        if (entry.size < 0 || entry.size > maxEntryBytes) {
          throw const AttachmentAnalysisException(
            'An Office document component exceeds the extraction size limit.',
          );
        }

        totalDeclaredBytes += entry.size;

        if (totalDeclaredBytes > maxTotalUncompressedBytes) {
          throw const AttachmentAnalysisException(
            'The expanded Office document exceeds the 4 MB safety limit.',
          );
        }

        final path = entry.name.replaceAll('\\', '/');

        if (path.startsWith('/') ||
            path.split('/').any((part) => part == '..')) {
          throw const AttachmentAnalysisException(
            'This Office document contains an unsafe internal file path.',
          );
        }

        if (entry.isFile) {
          if (entries.containsKey(path)) {
            throw const AttachmentAnalysisException(
              'This Office document contains duplicate internal file names.',
            );
          }
          entries[path] = entry;
        }
      },
    );

    if (archive.files.isEmpty || entries.isEmpty) {
      throw const AttachmentAnalysisException(
        'TIVA could not find readable content inside this Office document.',
      );
    }

    final extracted = switch (extension) {
      'docx' => _extractWord(entries),
      'xlsx' => _extractWorkbook(entries),
      'pptx' => _extractPresentation(entries),
      _ => '',
    };

    final normalized = extracted
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceAll(RegExp(r'[ \t]+\n'), '\n')
        .trim();

    if (normalized.isEmpty) {
      throw const AttachmentAnalysisException(
        'No readable text was found in this Office document.',
      );
    }

    final wasTruncated = normalized.length > maxExtractedCharacters;
    final content = wasTruncated
        ? normalized.substring(0, maxExtractedCharacters)
        : normalized;

    return <String, Object?>{
      'mimeType': mimeType,
      'content': content,
      'wasTruncated': wasTruncated,
    };
  }

  static String _extractWord(Map<String, ArchiveFile> entries) {
    final paths = <String>[
      'word/document.xml',
      'word/footnotes.xml',
      'word/endnotes.xml',
      'word/comments.xml',
      'word/header1.xml',
      'word/footer1.xml',
    ];

    final output = StringBuffer();

    for (final path in paths) {
      final xml = _readXml(entries, path);
      if (xml == null) continue;

      final document = XmlDocument.parse(xml);
      final paragraphs = document.descendantElements.where(
        (element) => element.name.local == 'p',
      );

      for (final paragraph in paragraphs) {
        final text = paragraph.descendantElements
            .where((element) => element.name.local == 't')
            .map((element) => element.innerText)
            .join();

        if (text.trim().isNotEmpty) {
          output.writeln(text);
        }
      }
    }

    return output.toString();
  }

  static String _extractWorkbook(Map<String, ArchiveFile> entries) {
    final sharedStrings = <String>[];
    final sharedXml = _readXml(entries, 'xl/sharedStrings.xml');

    if (sharedXml != null) {
      final document = XmlDocument.parse(sharedXml);

      for (final item in document.descendantElements.where(
        (element) => element.name.local == 'si',
      )) {
        final value = item.descendantElements
            .where((element) => element.name.local == 't')
            .map((element) => element.innerText)
            .join();

        sharedStrings.add(value);
      }
    }

    final worksheetPaths = entries.keys
        .where((path) => RegExp(r'^xl/worksheets/sheet\d+\.xml$').hasMatch(path))
        .toList()
      ..sort((a, b) {
        final aNumber = _numberFromPath(a);
        final bNumber = _numberFromPath(b);
        return aNumber.compareTo(bNumber);
      });

    if (worksheetPaths.length > maxWorksheets) {
      throw const AttachmentAnalysisException(
        'This workbook contains too many worksheets for safe analysis.',
      );
    }

    final output = StringBuffer();

    for (var sheetIndex = 0;
        sheetIndex < worksheetPaths.length;
        sheetIndex++) {
      final path = worksheetPaths[sheetIndex];
      final xml = _readXml(entries, path);
      if (xml == null) continue;

      output.writeln('Worksheet ${sheetIndex + 1}:');

      final document = XmlDocument.parse(xml);

      for (final row in document.descendantElements.where(
        (element) => element.name.local == 'row',
      )) {
        final values = <String>[];

        for (final cell in row.childElements.where(
          (element) => element.name.local == 'c',
        )) {
          final type = cell.getAttribute('t');
          final valueNode = cell.childElements.where(
            (element) => element.name.local == 'v',
          );

          final rawValue = valueNode.isEmpty
              ? ''
              : valueNode.first.innerText;

          var value = rawValue;

          if (type == 's') {
            final sharedIndex = int.tryParse(rawValue);
            if (sharedIndex != null &&
                sharedIndex >= 0 &&
                sharedIndex < sharedStrings.length) {
              value = sharedStrings[sharedIndex];
            }
          } else if (type == 'inlineStr') {
            value = cell.descendantElements
                .where((element) => element.name.local == 't')
                .map((element) => element.innerText)
                .join();
          } else if (type == 'b') {
            value = rawValue == '1' ? 'TRUE' : 'FALSE';
          }

          final formula = cell.childElements.where(
            (element) => element.name.local == 'f',
          );

          if (formula.isNotEmpty && rawValue.isNotEmpty) {
            value = '$value (formula: ${formula.first.innerText})';
          }

          values.add(value);
        }

        if (values.any((value) => value.isNotEmpty)) {
          output.writeln(values.join(' | '));
        }
      }
    }

    return output.toString();
  }

  static String _extractPresentation(Map<String, ArchiveFile> entries) {
    final slidePaths = entries.keys
        .where((path) => RegExp(r'^ppt/slides/slide\d+\.xml$').hasMatch(path))
        .toList()
      ..sort((a, b) {
        final aNumber = _numberFromPath(a);
        final bNumber = _numberFromPath(b);
        return aNumber.compareTo(bNumber);
      });

    if (slidePaths.length > maxSlides) {
      throw const AttachmentAnalysisException(
        'This presentation contains too many slides for safe analysis.',
      );
    }

    final output = StringBuffer();

    for (var index = 0; index < slidePaths.length; index++) {
      final xml = _readXml(entries, slidePaths[index]);
      if (xml == null) continue;

      final document = XmlDocument.parse(xml);
      final textRuns = document.descendantElements.where(
        (element) => element.name.local == 't',
      );

      final slideText = textRuns
          .map((element) => element.innerText.trim())
          .where((value) => value.isNotEmpty)
          .toList();

      if (slideText.isNotEmpty) {
        output.writeln('Slide ${index + 1}:');
        output.writeln(slideText.join(' '));
      }
    }

    return output.toString();
  }

  static String? _readXml(
    Map<String, ArchiveFile> entries,
    String path,
  ) {
    final entry = entries[path];
    if (entry == null) return null;

    if (entry.size > maxXmlCharacters) {
      throw const AttachmentAnalysisException(
        'An Office document XML component is too large to analyse safely.',
      );
    }

    final bytes = entry.readBytes();

    if (bytes == null) {
      throw const AttachmentAnalysisException(
        'TIVA could not read an Office document component.',
      );
    }

    if (bytes.length > maxXmlCharacters) {
      throw const AttachmentAnalysisException(
        'An Office document XML component exceeds the reading limit.',
      );
    }

    try {
      return utf8.decode(bytes, allowMalformed: false);
    } on FormatException {
      throw const AttachmentAnalysisException(
        'TIVA could not decode an Office document component as UTF-8.',
      );
    }
  }

  static int _numberFromPath(String path) {
    final match = RegExp(r'(\d+)\.xml$').firstMatch(path);
    return int.tryParse(match?.group(1) ?? '') ?? 0;
  }

  static String _extensionOf(String name) {
    final trimmed = name.trim();
    final dot = trimmed.lastIndexOf('.');
    if (dot < 0 || dot == trimmed.length - 1) return '';
    return trimmed.substring(dot + 1).toLowerCase();
  }
}

Map<String, Object?> _extractOfficeInBackground(
  Map<String, Object?> arguments,
) {
  try {
    final name = arguments['name'];
    final bytes = arguments['bytes'];

    if (name is! String || bytes is! Uint8List) {
      throw const AttachmentAnalysisException(
        'The selected Office document could not be read.',
      );
    }

    return OfficeAttachmentExtractor._extractSync(
      name: name,
      bytes: bytes,
    );
  } on AttachmentAnalysisException catch (error) {
    return <String, Object?>{'error': error.message};
  } catch (_) {
    return <String, Object?>{
      'error': 'TIVA could not safely extract text from this Office document.',
    };
  }
}
