class TivaSpeechNormalizer {
  static String normalize(String input) {
    var text = input;

    // Remove fenced code blocks and their contents.
    text = text.replaceAll(
      RegExp(r'```[\s\S]*?```'),
      ' ',
    );

    // Convert display and inline LaTeX delimiters.
    text = text
        .replaceAll(r'\[', ' ')
        .replaceAll(r'\]', ' ')
        .replaceAll(r'\(', ' ')
        .replaceAll(r'\)', ' ')
        .replaceAll(r'\$', ' ')
        .replaceAll(r'$', ' ');

    // Preserve the meaning of negative logarithms in spoken output.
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

    // Parentheses are structural, not words to be spoken.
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

    // Keep image descriptions, not Markdown image syntax.
    text = text.replaceAllMapped(
      RegExp(r'!\[([^\]]*)\]\([^)]+\)'),
      (match) => match.group(1) ?? '',
    );

    // Remove Markdown links, retaining their readable labels.
    text = text.replaceAllMapped(
      RegExp(r'\[([^\]]+)\]\([^)]+\)'),
      (match) => match.group(1) ?? '',
    );

    // Remove HTML tags.
    text = text.replaceAll(RegExp(r'<[^>]*>'), ' ');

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

    // Remove inline code and Markdown emphasis markers.
    text = text.replaceAll('`', '');
    text = text.replaceAll('**', '');
    text = text.replaceAll('__', '');
    text = text.replaceAll('~~', '');
    text = text.replaceAll('*', '');
    text = text.replaceAll('_', '');

    // Remove remaining LaTeX formatting commands and braces.
    text = text.replaceAll(
      RegExp(r'\\[a-zA-Z]+'),
      ' ',
    );
    text = text.replaceAll(RegExp(r'[{}]'), ' ');

    // Avoid reading formatting punctuation aloud.
    text = text.replaceAll(RegExp(r'[*#`]'), ' ');
    text = text.replaceAll(RegExp(r'\s+'), ' ').trim();

    return text;
  }
}
