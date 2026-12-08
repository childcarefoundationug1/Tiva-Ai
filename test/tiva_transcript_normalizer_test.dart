import 'package:flutter_test/flutter_test.dart';
import 'package:tiva_ai/services/tiva_transcript_normalizer.dart';

void main() {
  group('TIVA transcript normalization', () {
    test('corrects who created Diva', () {
      expect(
        TivaTranscriptNormalizer.normalize('Who created Diva?'),
        'Who created TIVA?',
      );
    });

    test('corrects explicit Diva AI references', () {
      expect(
        TivaTranscriptNormalizer.normalize('Tell me about Diva AI'),
        'Tell me about TIVA AI',
      );
    });

    test('corrects founder references', () {
      expect(
        TivaTranscriptNormalizer.normalize('Who is the founder of Diva?'),
        'Who is the founder of TIVA?',
      );
    });

    test('corrects questions about TIVA capabilities', () {
      expect(
        TivaTranscriptNormalizer.normalize('What can Diva do?'),
        'What can TIVA do?',
      );
    });

    test('corrects questions about how TIVA works', () {
      expect(
        TivaTranscriptNormalizer.normalize('How does Diva work?'),
        'How does TIVA work?',
      );
    });

    test('preserves ordinary uses of diva', () {
      expect(
        TivaTranscriptNormalizer.normalize('She is a diva singer.'),
        'She is a diva singer.',
      );
    });

    test('preserves unrelated standalone Diva references', () {
      expect(
        TivaTranscriptNormalizer.normalize('Diva is a singer.'),
        'Diva is a singer.',
      );
    });

    test('preserves existing TIVA spelling', () {
      expect(
        TivaTranscriptNormalizer.normalize('Who created TIVA?'),
        'Who created TIVA?',
      );
    });
  });
}
