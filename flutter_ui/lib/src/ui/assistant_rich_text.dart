import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../bridge/host_bridge.dart';
import '../model/tool_content.dart';
import '../theme/dsh_theme.dart';
import '../theme/dsh_tokens.dart';

/// Ready-to-wire assistant Markdown renderer with explicit data charts.
///
/// Parsing is memoised per markdown string: a rebuild with unchanged source
/// (scrolling, hover, disclosure) must not re-split a long transcript body.
/// Streaming still re-parses, but only for the one block whose text changed.
class AssistantRichText extends StatefulWidget {
  const AssistantRichText({super.key, required this.markdown});
  final String markdown;
  @override
  State<AssistantRichText> createState() => _AssistantRichTextState();
}

class _AssistantRichTextState extends State<AssistantRichText> {
  List<_Block> _blocks = const [];
  String? _parsedFor;
  List<Widget>? _children;
  String? _childrenFor;

  void _ensureParsed() {
    if (_parsedFor == widget.markdown) return;
    _parsedFor = widget.markdown;
    _blocks = _parse(_stripRawToolCalls(widget.markdown));
    _children = null;
    _childrenFor = null;
  }

  @override
  Widget build(BuildContext context) {
    _ensureParsed();
    final palette = DshPalette.of(context);
    // Rebuilding with identical input must hand Flutter the same child
    // instances. A fresh subtree marks the whole paragraph dirty and re-lays
    // out every line, which is exactly what scrolling did on long transcripts.
    final key =
        _parsedFor! + _keySeparator + identityHashCode(palette).toString();
    if (_children == null || _childrenFor != key) {
      _children = [
        for (var i = 0; i < _blocks.length; i++)
          _buildBlock(context, _blocks[i], i),
      ];
      _childrenFor = key;
    }
    return Column(
      key: const ValueKey('assistant-rich-text'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: _children!,
    );
  }
}

Widget _buildBlock(BuildContext context, _Block block, int index) {
  if (block is _ChartBlock)
    return _ChartView(
      key: ValueKey('assistant-data-chart-' + block.type),
      block: block,
    );
  if (block is _TableBlock) return _TableView(block: block);
  if (block is _CodeBlock) {
    return Padding(
      padding: EdgeInsets.only(top: index == 0 ? 0 : 10, bottom: 2),
      child: _CodeBlockView(block: block),
    );
  }
  final textBlock = block as _TextBlock;
  final text = textBlock.text;
  if (textBlock.literal) {
    return Padding(
      padding: EdgeInsets.only(top: index == 0 ? 0 : 8),
      child: SelectableText(text),
    );
  }
  if (text.trim().isEmpty) return const SizedBox(height: 8);
  final heading = RegExp(r'^\s*(#{1,3})\s+(.+)$').firstMatch(text);
  final quote = text.trimLeft().startsWith('> ');
  final bullet = RegExp(r'^\s*(?:[-*]|\d+[.)])\s+(.+)$').firstMatch(text);
  final colors = DshPalette.of(context);
  final style = TextStyle(
    color: colors.ink,
    fontSize: heading == null ? 16.0 : 20.0 - heading.group(1)!.length,
    fontWeight: heading != null ? FontWeight.w700 : FontWeight.w400,
    height: 1.55,
  );
  final content =
      heading?.group(2) ??
      (quote ? text.trim().substring(2) : bullet?.group(1) ?? text);
  final child = spansFor(content, style, colors);
  return Padding(
    key: ValueKey('assistant-markdown-block-' + index.toString()),
    padding: EdgeInsets.only(top: index == 0 ? 0 : 8),
    child: quote
        ? Container(
            padding: const EdgeInsets.only(left: 12),
            decoration: BoxDecoration(
              border: Border(left: BorderSide(color: colors.ice, width: 3)),
            ),
            child: child,
          )
        : bullet != null
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('•  ', style: style),
              Expanded(child: child),
            ],
          )
        : child,
  );
}

Widget spansFor(String text, TextStyle style, DshColors colors) {
  if (text.contains('<script')) return Text(text, style: style);
  if (!text.contains('**') &&
      !text.contains('__') &&
      !text.contains('`') &&
      // [name](path) links: a local file link has no web scheme to spot.
      !text.contains('](') &&
      !_webScheme.hasMatch(text)) {
    return SelectableText(text, style: style);
  }
  return _SelectableInline(text: text, style: style, colors: colors);
}

/// Key separator that cannot occur inside markdown text.
const String _keySeparator = '\u0001';

final _webScheme = RegExp(r'https?://', caseSensitive: false);
final _inlineToken = RegExp(
  r'(\x60+)([^\n]*?)\1|(!?)\[([^\]\n]+)\]\((<[^>\n]+>|(?:[^()\s]|\([^()\n]*\))+)\)'
  r'|(\*\*|__)(.+?)\6|<(https?://[^<>\s]+)>|\b(https?://[^\s<>\x60]+)',
  caseSensitive: false,
);
final _trailingPunctuation = RegExp(
  r'[.,;:!?\u3001\u3002\uff0c\uff01\uff1f\uff1b\uff1a]+$',
);

class _SelectableInline extends StatefulWidget {
  const _SelectableInline({
    required this.text,
    required this.style,
    required this.colors,
  });

  final String text;
  final TextStyle style;
  final DshColors colors;

  @override
  State<_SelectableInline> createState() => _SelectableInlineState();
}

class _SelectableInlineState extends State<_SelectableInline> {
  final _recognizers = <TapGestureRecognizer>[];

  /// Built spans are reused across rebuilds. Scrolling rebuilds every visible
  /// row; without this cache each frame re-split the whole body and created one
  /// TapGestureRecognizer per link, which is what made long transcripts freeze.
  TextSpan? _span;
  String? _spanKey;

  void _disposeRecognizers() {
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
    _recognizers.clear();
  }

  void _invalidateSpans() {
    _span = null;
    _spanKey = null;
    _disposeRecognizers();
  }

  @override
  void didUpdateWidget(covariant _SelectableInline oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text ||
        oldWidget.style != widget.style ||
        !identical(oldWidget.colors, widget.colors)) {
      _invalidateSpans();
    }
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final key =
        widget.text +
        _keySeparator +
        widget.style.toString() +
        _keySeparator +
        identityHashCode(widget.colors).toString();
    if (_span == null || _spanKey != key) {
      // Recognizers belong to the spans about to be replaced.
      _disposeRecognizers();
      // One stable TextSpan per text: a fresh wrapper each frame forces the
      // paragraph to be re-laid-out, which is what froze long transcripts.
      _span = TextSpan(children: _inline(widget.text, widget.style));
      _spanKey = key;
    }
    return SelectableText.rich(_span!);
  }

  List<TextSpan> _inline(String text, TextStyle style) {
    final spans = <TextSpan>[];
    var cursor = 0;
    for (final match in _inlineToken.allMatches(text)) {
      if (match.start > cursor) {
        spans.add(
          TextSpan(text: text.substring(cursor, match.start), style: style),
        );
      }
      final literal = match[0]!;
      final code = match[2];
      final target = match[5];
      final bold = match[7];
      final autoLink = match[8];
      final bareLink = match[9];
      if (code != null) {
        spans.add(
          TextSpan(
            text: code,
            style: style.copyWith(
              fontWeight: FontWeight.w500,
              fontFamily: 'monospace',
              color: widget.colors.terminal,
            ),
          ),
        );
      } else if (target != null && match[3]!.isEmpty) {
        final uri = target.startsWith('<')
            ? target.substring(1, target.length - 1)
            : target;
        // A link the host cannot open here (a local file path) shows its name
        // only; the raw [name](<path>) markup must never reach the reader.
        spans.add(
          _link(match[4]!, uri, style) ??
              TextSpan(
                text: match[4]!,
                style: style.copyWith(
                  fontWeight: FontWeight.w500,
                  color: widget.colors.terminal,
                ),
              ),
        );
      } else if (bold != null) {
        spans.addAll(
          _inline(bold, style.copyWith(fontWeight: FontWeight.w700)),
        );
      } else if (autoLink != null) {
        spans.add(
          _link(autoLink, autoLink, style) ??
              TextSpan(text: literal, style: style),
        );
      } else if (bareLink != null) {
        final uri = _trimBareLink(bareLink);
        final link = _link(uri, uri, style);
        if (link == null) {
          spans.add(TextSpan(text: literal, style: style));
        } else {
          spans.add(link);
          if (uri.length < literal.length) {
            spans.add(
              TextSpan(text: literal.substring(uri.length), style: style),
            );
          }
        }
      } else {
        spans.add(TextSpan(text: literal, style: style));
      }
      cursor = match.end;
    }
    if (cursor < text.length) {
      spans.add(TextSpan(text: text.substring(cursor), style: style));
    }
    return spans;
  }

  TextSpan? _link(String label, String uri, TextStyle style) {
    final resource = OutputResource(
      id: uri,
      title: label,
      uri: uri,
      kind: ResourceKind.link,
    );
    if (resource.openableUri == null) return null;
    final recognizer = TapGestureRecognizer()
      ..onTap = () async {
        if (await HostBridge.openResource(resource) || !mounted) return;
        ScaffoldMessenger.maybeOf(context)
            ?.showSnackBar(const SnackBar(content: Text('无法打开链接')));
      };
    _recognizers.add(recognizer);
    return TextSpan(
      text: label,
      style: style.copyWith(
        color: widget.colors.sendBlue,
        decoration: TextDecoration.underline,
        decorationColor: widget.colors.sendBlue,
      ),
      mouseCursor: SystemMouseCursors.click,
      recognizer: recognizer,
    );
  }
}

/// Skip Markdown examples and stop at the matching tag, not the end of the reply.
String _stripRawToolCalls(String text) {
  if (!_rawToolHint.hasMatch(text)) return text;
  return text.replaceAllMapped(_rawToolBlock, (match) {
    if (match[1] != null || match[2] != null) return match[0]!;
    return '\n（模型以文本写出了一次工具调用，已省略）\n';
  });
}

final _rawToolHint = RegExp(r'tool▁call|<tool_call>|<function_calls>|<｜DSML｜');
final _rawToolBlock = RegExp(
  r'(`{3,}|~{3,})[\s\S]*?(?:\1|$)|(`+)[^\n]*?\2'
  r'|<｜tool▁calls▁begin｜>[\s\S]*?(?:<｜tool▁calls▁end｜>|$)'
  r'|<tool_call>[\s\S]*?(?:</tool_call>|$)'
  r'|<function_calls>[\s\S]*?(?:</function_calls>|$)'
  r'|<｜DSML｜([\w-]+)\b[^>]*>[\s\S]*?(?:</｜DSML｜\3>|$)',
);

String _trimBareLink(String url) {
  // A balanced closing bracket can be part of a URL; surrounding prose isn't.
  final closers = {')': '(', ']': '[', '}': '{'};
  final balance = <String, int>{};
  for (final entry in closers.entries) {
    balance[entry.key] =
        entry.key.allMatches(url).length - entry.value.allMatches(url).length;
  }
  while (url.isNotEmpty) {
    final trimmed = url.replaceFirst(_trailingPunctuation, '');
    final last = trimmed.isEmpty ? '' : trimmed[trimmed.length - 1];
    final extra = balance[last] ?? 0;
    if (extra <= 0) return trimmed;
    url = trimmed.substring(0, trimmed.length - 1);
    balance[last] = extra - 1;
  }
  return url;
}

List<_Block> _parse(String source) {
  final lines = source.replaceAll('\r\n', '\n').split('\n');
  final out = <_Block>[];
  var i = 0;
  var prose = <String>[];
  void flush() {
    if (prose.isNotEmpty) {
      out.add(_TextBlock(prose.join('\n')));
      prose = [];
    }
  }

  while (i < lines.length) {
    final fence = _fenceOpen.firstMatch(lines[i]);
    if (fence != null && fence.group(1) != 'chart') {
      flush();
      i++;
      final code = <String>[];
      while (i < lines.length && !_fenceClose.hasMatch(lines[i])) {
        code.add(lines[i++]);
      }
      // An unclosed fence is a block still streaming in: show it as code
      // now rather than as prose that jumps into a box when it closes.
      if (i < lines.length) i++;
      out.add(_CodeBlock(fence.group(1) ?? '', code.join(_newline)));
      continue;
    }
    if (lines[i].trim() == '```chart') {
      flush();
      final start = i++;
      final data = <String, double>{};
      String? type;
      var valid = true;
      while (i < lines.length && lines[i].trim() != '```') {
        final line = lines[i++].trim();
        if (line.isEmpty) continue;
        final split = line.indexOf(':');
        if (split <= 0) {
          valid = false;
          continue;
        }
        final key = line.substring(0, split).trim();
        final valueText = line.substring(split + 1).trim();
        if (key == 'type') {
          if (type != null) valid = false;
          type = valueText;
        } else {
          final value = double.tryParse(valueText);
          if (value == null ||
              !value.isFinite ||
              value < 0 ||
              data.length >= 12 ||
              data.containsKey(key)) {
            valid = false;
          } else {
            data[key] = value;
          }
        }
      }
      final closed = i < lines.length;
      if (closed) i++;
      if (closed &&
          valid &&
          (type == 'comparison' || type == 'category') &&
          data.isNotEmpty) {
        out.add(_ChartBlock(type!, data));
      } else {
        out.add(_TextBlock(lines.sublist(start, i).join('\n'), literal: true));
      }
      continue;
    }
    if (i + 1 < lines.length &&
        lines[i].contains('|') &&
        RegExp(r'^\s*\|?\s*:?-{3,}:?\s*(?:\|\s*:?-{3,}:?\s*)+\|?\s*$')
            .hasMatch(lines[i + 1])) {
      flush();
      final rows = <List<String>>[_cells(lines[i])];
      i += 2;
      while (i < lines.length &&
          lines[i].contains('|') &&
          lines[i].trim().isNotEmpty) {
        rows.add(_cells(lines[i]));
        i++;
      }
      out.add(_TableBlock(rows));
      continue;
    }
    if (lines[i].trim().isEmpty) {
      flush();
      i++;
    } else {
      prose.add(lines[i]);
      i++;
    }
  }
  flush();
  return out;
}

List<String> _cells(String line) {
  final source = line.trim();
  final cells = <String>[];
  final cell = StringBuffer();
  var endsWithSeparator = false;
  for (var i = 0; i < source.length; i++) {
    final char = source[i];
    endsWithSeparator = false;
    if (char == r'\' &&
        i + 1 < source.length &&
        (source[i + 1] == '|' || source[i + 1] == r'\')) {
      cell.write(source[++i]);
    } else if (char == '|') {
      endsWithSeparator = true;
      if (i != 0) cells.add(cell.toString().trim());
      cell.clear();
    } else {
      cell.write(char);
    }
  }
  if (!endsWithSeparator) cells.add(cell.toString().trim());
  return cells;
}

final _fenceOpen = RegExp(r'^\s{0,3}`{3,}\s*([\w+#.-]*)\s*$');
const _newline = '\n';
final _fenceClose = RegExp(r'^\s{0,3}`{3,}\s*$');

abstract class _Block {
  const _Block();
}

class _TextBlock extends _Block {
  const _TextBlock(this.text, {this.literal = false});
  final String text;
  final bool literal;
}

class _CodeBlock extends _Block {
  const _CodeBlock(this.language, this.code);
  final String language;
  final String code;
}

class _TableBlock extends _Block {
  const _TableBlock(this.rows);
  final List<List<String>> rows;
}

class _ChartBlock extends _Block {
  const _ChartBlock(this.type, this.values);
  final String type;
  final Map<String, double> values;
}

class _TableView extends StatelessWidget {
  const _TableView({required this.block});
  final _TableBlock block;
  @override
  Widget build(BuildContext context) {
    final colors = DshPalette.of(context);
    final width = block.rows.first.length;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: DecoratedBox(
          key: const ValueKey('assistant-markdown-table'),
          decoration: BoxDecoration(
            border: Border.all(color: colors.line),
            borderRadius: BorderRadius.circular(DshTokens.of(context).radius.sm),
          ),
          child: Table(
            defaultColumnWidth: const IntrinsicColumnWidth(),
            border: TableBorder.symmetric(
              inside: BorderSide(color: colors.line),
            ),
            children: [
              for (var row = 0; row < block.rows.length; row++)
                TableRow(
                  decoration: BoxDecoration(
                    color: row == 0 ? colors.surfaceRaised : null,
                  ),
                  children: [
                    for (var cell = 0; cell < width; cell++)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        child: spansFor(
                          cell < block.rows[row].length
                              ? block.rows[row][cell]
                              : '',
                          TextStyle(
                            color: colors.ink,
                            fontSize: DshTokens.of(context).text.label,
                            fontWeight: row == 0
                                ? FontWeight.w700
                                : FontWeight.w400,
                          ),
                          colors,
                        ),
                      ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ChartView extends StatelessWidget {
  const _ChartView({super.key, required this.block});
  final _ChartBlock block;
  @override
  Widget build(BuildContext context) {
    final colors = DshPalette.of(context);
    final max = block.values.values.reduce((a, b) => a > b ? a : b);
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: colors.surface.withValues(alpha: .7),
          border: Border.all(color: colors.line),
          borderRadius: BorderRadius.circular(DshTokens.of(context).radius.sm),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final entry in block.values.entries)
              Padding(
                key: ValueKey('assistant-chart-bar-' + entry.key),
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Row(
                  children: [
                    SizedBox(
                      width: 64,
                      child: Text(
                        entry.key,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: colors.inkSoft, fontSize: DshTokens.of(context).text.label),
                      ),
                    ),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(DshTokens.of(context).radius.xs),
                        child: LinearProgressIndicator(
                          value: max == 0 ? 0 : entry.value / max,
                          minHeight: 10,
                          backgroundColor: colors.surfaceRaised,
                          color: block.type == 'comparison'
                              ? colors.ice
                              : colors.terminal,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      _number(entry.value),
                      style: TextStyle(
                        color: colors.ink,
                        fontSize: DshTokens.of(context).text.label,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

String _number(double value) => value == value.roundToDouble()
    ? value.toInt().toString()
    : value.toString();

/// A fenced code block: a quiet header with the language and a copy action,
/// then the code in monospace. Lines keep their breaks and indentation and
/// scroll sideways, because wrapped code reads as different code.
class _CodeBlockView extends StatefulWidget {
  const _CodeBlockView({required this.block});
  final _CodeBlock block;

  @override
  State<_CodeBlockView> createState() => _CodeBlockViewState();
}

class _CodeBlockViewState extends State<_CodeBlockView> {
  static const _confirmTime = DshWaits.notice;
  Timer? _reset;
  bool _copied = false;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.block.code));
    if (!mounted) return;
    _reset?.cancel();
    setState(() => _copied = true);
    _reset = Timer(_confirmTime, () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  void dispose() {
    _reset?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = DshPalette.of(context);
    final language = widget.block.language.trim();
    final meta = TextStyle(
      color: colors.inkFaint,
      fontSize: DshTokens.of(context).text.meta,
      height: 1.2,
      fontWeight: FontWeight.w500,
    );
    return DecoratedBox(
      key: const ValueKey('assistant-code-block'),
      decoration: BoxDecoration(
        color: Color.alphaBlend(
          colors.ink.withValues(alpha: .035),
          colors.surface,
        ),
        borderRadius: BorderRadius.circular(DshTokens.of(context).radius.sm),
        border: Border.all(color: colors.line.withValues(alpha: .7)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 12),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    language.isEmpty ? '代码' : language,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: meta,
                  ),
                ),
                Semantics(
                  liveRegion: _copied,
                  child: TextButton.icon(
                    key: const ValueKey('assistant-code-copy'),
                    onPressed: _copy,
                    style: TextButton.styleFrom(
                      foregroundColor: _copied ? colors.good : colors.inkSoft,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      minimumSize: const Size(48, 36),
                      tapTargetSize: MaterialTapTargetSize.padded,
                      textStyle: TextStyle(fontSize: DshTokens.of(context).text.meta),
                    ),
                    icon: Icon(
                      _copied ? Icons.check_rounded : Icons.copy_rounded,
                      size: 15,
                    ),
                    label: Text(_copied ? '已复制' : '复制'),
                  ),
                ),
              ],
            ),
          ),
          Divider(
            height: 1,
            thickness: 1,
            color: colors.line.withValues(alpha: .6),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
            child: SelectableText(
              widget.block.code,
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: DshTokens.of(context).text.mono,
                height: 1.5,
                color: colors.ink,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
