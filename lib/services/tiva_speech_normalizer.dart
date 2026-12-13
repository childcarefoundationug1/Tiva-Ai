class TivaSpeechNormalizer {
  static String normalize(String input) {
    var text = input;

    // Remove fenced code blocks and their contents.
    text = text.replaceAll(
      RegExp(r'```[\s\S]*?```'),
      ' ',
    );

    // Preserve inline code exactly as written.
    final inlineCode = <String, String>{};
    text = text.replaceAllMapped(
      RegExp(r'`([^`]*)`'),
      (match) {
        final token = 'TIVAINLINECODE${inlineCode.length}TOKEN';
        inlineCode[token] = match.group(1) ?? '';
        return token;
      },
    );

    // Extract image descriptions before processing Markdown links.
    text = text.replaceAllMapped(
      RegExp(r'!\[([^\]]*)\]\([^)]+\)'),
      (match) => match.group(1) ?? '',
    );

    // Keep Markdown link labels and remove their URLs.
    text = text.replaceAllMapped(
      RegExp(r'\[([^\]]+)\]\([^)]+\)'),
      (match) => match.group(1) ?? '',
    );

    // Remove HTML tags.
    text = text.replaceAll(RegExp(r'<[^>]*>'), ' ');

    // Convert display and inline LaTeX delimiters.
    text = text
        .replaceAll(r'\[', ' ')
        .replaceAll(r'\]', ' ')
        .replaceAll(r'\(', ' ')
        .replaceAll(r'\)', ' ')
        .replaceAll(r'\$', ' ')
        .replaceAll(r'$', ' ');

    // Preserve the meaning of negative logarithms.
    text = text
        .replaceAll(r'-\log', ' negative log ')
        .replaceAll('-log', ' negative log ');

    // Common mathematical LaTeX commands.
    text = text
        .replaceAll(r'\log', ' log ')
        .replaceAll(r'\ln', ' natural log ')
        .replaceAll(r'\sqrt', ' square root of ')
        .replaceAll(r'\times', ' times ')
        .replaceAll(r'\cdot', ' times ')
        .replaceAll(r'\div', ' divided by ')
        .replaceAll(r'\pm', ' plus or minus ')
        .replaceAll(r'\pi', ' pi ')
        .replaceAll(r'\leq', ' less than or equal to ')
        .replaceAll(r'\geq', ' greater than or equal to ')
        .replaceAll(r'\neq', ' not equal to ')
        .replaceAll(r'\approx', ' approximately ')
        .replaceAll(r'\infty', ' infinity ');

    // Make logarithm arguments sound natural.
    text = text.replaceAllMapped(
      RegExp(r'\blog\s*\(([^()]*)\)'),
      (match) => 'log of ${match.group(1)}',
    );

    // Speak decimal digits individually after the decimal point.
    const digitWords = [
      'zero', 'one', 'two', 'three', 'four',
      'five', 'six', 'seven', 'eight', 'nine',
    ];

    text = text.replaceAllMapped(
      RegExp(r'\b(\d+)\.(\d+)\b'),
      (match) {
        final whole = match.group(1)!;
        final decimal = match.group(2)!
            .split('')
            .map((digit) => digitWords[int.parse(digit)])
            .join(' ');
        return '$whole point $decimal';
      },
    );

    // Parentheses are structural outside protected inline code.
    text = text.replaceAll(RegExp(r'[()]'), ' ');

    // Convert common mathematical operators.
    text = text
        .replaceAll('−', ' minus ')
        .replaceAll('×', ' times ')
        .replaceAll('÷', ' divided by ')
        .replaceAll('≤', ' less than or equal to ')
        .replaceAll('≥', ' greater than or equal to ')
        .replaceAll('≠', ' not equal to ')
        .replaceAll('≈', ' approximately ')
        .replaceAll('∞', ' infinity ')
        .replaceAll('=', ' equals ')
        .replaceAll('+', ' plus ')
        .replaceAll('/', ' divided by ');

    // Remove heading, quote and list markers.
    text = text.replaceAll(
      RegExp(r'^\s{0,3}#{1,6}\s*', multiLine: true),
      '',
    );
    text = text.replaceAll(
      RegExp(r'^\s*>\s?', multiLine: true),
      '',
    );
    text = text.replaceAll(
      RegExp(r'^\s*[-+*]\s+', multiLine: true),
      '',
    );
    text = text.replaceAll(
      RegExp(r'^\s*\d+[.)]\s+', multiLine: true),
      '',
    );

    // Remove Markdown emphasis markers.
    text = text
        .replaceAll('**', '')
        .replaceAll('__', '')
        .replaceAll('~~', '')
        .replaceAll('*', '')
        .replaceAll('_', '');

    // Remove remaining LaTeX formatting commands and braces.
    text = text.replaceAll(
      RegExp(r'\\[a-zA-Z]+'),
      ' ',
    );
    text = text.replaceAll(RegExp(r'[{}]'), ' ');

    // Normalize whitespace.
    text = text.replaceAll(RegExp(r'[*#`]'), ' ');
    text = text.replaceAll(RegExp(r'\s+'), ' ').trim();

    // Restore inline code after all formatting transformations.
    for (final entry in inlineCode.entries) {
      text = text.replaceAll(entry.key, entry.value);
    }

    return text;
  }
}
