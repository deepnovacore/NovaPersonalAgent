/// [text] without its markdown: code blocks, bare links and table rules are
/// dropped; link text, list items and the words inside marks are kept. For
/// places that show or speak a reply as plain text (a preview, read aloud).
String markdownPlain(String text) {
  var s = text.replaceAll(RegExp(r'```[\s\S]*?```'), ' ');
  s = s.replaceAllMapped(
    RegExp(r'!?\[([^\]]*)\]\([^)]*\)'),
    (m) => m.group(1)!,
  );
  s = s.replaceAll(RegExp(r'https?://\S+'), '');
  s = s.replaceAllMapped(RegExp(r'`([^`]*)`'), (m) => m.group(1)!);
  s = s.replaceAll(
    RegExp(r'^\s{0,3}(#{1,6}|>|[-*+]|\d+[.)])\s+', multiLine: true),
    '',
  );
  s = s.replaceAll(RegExp(r'(\*\*|__|\*|~~)'), '');
  s = s.replaceAll(RegExp(r'^\s*\|?[-:| ]{3,}\|?\s*$', multiLine: true), '');
  s = s.replaceAll('|', ' ');
  return s
      .replaceAll(RegExp(r'[ \t]+'), ' ')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trim();
}
