class TivaTranscriptNormalizer {
  TivaTranscriptNormalizer._();

  static final List<RegExp> _brandContexts = [
    RegExp(
      r'\b((?:who\s+(?:created|made|founded|built|developed)|'
      r'tell\s+me\s+about|what\s+is|what\'s|who\s+is|who\'s|'
      r'how\s+does|what\s+can|founder\s+of|creator\s+of|'
      r'talk\s+to|speak\s+to|ask|use)\s+(?:the\s+)?)diva\b',
      caseSensitive: false,
    ),
  ];

  static String normalize(String input) {
    var result = input;

    // "Diva AI" is an explicit product-name context.
    result = result.replaceAll(
      RegExp(r'\bdiva(?=\s+AI\b)', caseSensitive: false),
      'TIVA',
    );

    // Correct "Diva" only when the surrounding phrase indicates
    // a question or instruction about the TIVA AI product.
    for (final pattern in _brandContexts) {
      result = result.replaceAllMapped(
        pattern,
        (match) => '${match.group(1)}TIVA',
      );
    }

    return result;
  }
}
