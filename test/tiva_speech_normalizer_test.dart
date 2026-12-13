import 'package:flutter_test/flutter_test.dart';
import 'package:tiva_ai/services/tiva_speech_normalizer.dart';

void main() {
  group('TIVA speech normalization', () {
    test('removes Markdown headings', () {
      expect(
        TivaSpeechNormalizer.normalize('### Strong bases'),
        'Strong bases',
      );
    });

    test('removes bold and italic formatting', () {
      expect(
        TivaSpeechNormalizer.normalize('**pH** and *acidity*'),
        'pH and acidity',
      );
    });

    test('converts the example pH equation naturally', () {
      expect(
        TivaSpeechNormalizer.normalize(
          r'$pH = -\log(0.01) = 2$',
        ),
        'pH equals negative log of 0 point zero one equals 2',
      );
    });

    test('removes numbered and unordered list markers', () {
      expect(
        TivaSpeechNormalizer.normalize(
          '1. First point\n- Second point',
        ),
        'First point Second point',
      );
    });

    test('keeps Markdown link labels but removes the URL', () {
      expect(
        TivaSpeechNormalizer.normalize(
          'Read [this guide](https://example.com) today.',
        ),
        'Read this guide today.',
      );
    });

    test('keeps Markdown image descriptions without punctuation', () {
      expect(
        TivaSpeechNormalizer.normalize('![Water cycle](image.png)'),
        'Water cycle',
      );
    });

    test('removes inline code formatting', () {
      expect(
        TivaSpeechNormalizer.normalize('Use `print()` here.'),
        'Use print() here.',
      );
    });

    test('converts common mathematical operators', () {
      expect(
        TivaSpeechNormalizer.normalize('2 × 3 = 6'),
        '2 times 3 equals 6',
      );
    });

    test('preserves ordinary sentences', () {
      expect(
        TivaSpeechNormalizer.normalize(
          'Water is neutral at pH seven.',
        ),
        'Water is neutral at pH seven.',
      );
    });

    test('handles empty input', () {
      expect(TivaSpeechNormalizer.normalize('  '), '');
    });
  });
}
