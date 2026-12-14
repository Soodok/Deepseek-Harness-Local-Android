/// Terminal control sequences (colours, cursor moves, window titles, links)
/// that command-line tools print for a real terminal. A tool card is not a
/// terminal, so it shows the words without them.
///
/// Covers ESC-introduced CSI (`ESC [ … final`), OSC (`ESC ] … BEL` or
/// `ESC ] … ESC \`), the two-byte escapes, and the 8-bit CSI (U+009B).
final _terminalCode = RegExp(
  r'\x1B\][^\x07\x1B]*(?:\x07|\x1B\\)' // OSC: titles, hyperlinks
  r'|(?:\x1B\[|\x9B)[0-?]*[ -/]*[@-~]' // CSI: colours, cursor moves
  r'|\x1B[@-Z\\-_]', // two-byte escapes
);

/// [text] without terminal control sequences. Text that has none comes back
/// as the same object, so streaming rebuilds of plain output cost one scan.
String withoutTerminalCodes(String text) {
  if (!text.contains('\x1B') && !text.contains('\x9B')) return text;
  return text.replaceAll(_terminalCode, '');
}
