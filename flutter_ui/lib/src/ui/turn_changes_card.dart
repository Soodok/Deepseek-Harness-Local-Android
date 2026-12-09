import 'package:material_ui/material_ui.dart';

import '../model/workspace_changes.dart';
import '../theme/dsh_theme.dart';
import '../transport/native_action_transport.dart';
import '../transport/turn_changes_service.dart';
import 'sheet_chrome.dart';

/// The closing line of a turn that changed files: how many, and how many
/// lines came and went. Tapping it opens the files and their comparison.
class TurnChangesCapsule extends StatefulWidget {
  const TurnChangesCapsule({super.key, required this.ref, this.source});

  final WorkspaceChangesRef ref;

  /// Null on a surface that cannot read the Host (a preview): the line still
  /// says files changed, without opening anything.
  final TurnChangesSource? source;

  @override
  State<TurnChangesCapsule> createState() => _TurnChangesCapsuleState();
}

class _TurnChangesCapsuleState extends State<TurnChangesCapsule> {
  Future<TurnChangesView>? _view;

  @override
  void initState() {
    super.initState();
    _view = widget.source?.load(widget.ref);
  }

  @override
  void didUpdateWidget(TurnChangesCapsule old) {
    super.didUpdateWidget(old);
    if (old.ref != widget.ref || !identical(old.source, widget.source)) {
      _view = widget.source?.load(widget.ref);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    final source = widget.source;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Align(
        alignment: Alignment.centerLeft,
        child: FutureBuilder<TurnChangesView>(
          future: _view,
          builder: (context, snapshot) {
            final view = snapshot.data;
            final live = view?.live;
            final count = view?.fileCount ?? 0;
            final label = count > 0
                ? '改动 ' + count.toString() + ' 个文件'
                : '本回合改动了文件';
            return TextButton(
              key: ValueKey('turn-changes-' + widget.ref.seq.toString()),
              onPressed: source == null
                  ? null
                  : () => showTurnChangesSheet(
                      context,
                      ref: widget.ref,
                      source: source,
                    ),
              style: TextButton.styleFrom(
                padding: EdgeInsets.zero,
                minimumSize: const Size(0, 36),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                shape: const StadiumBorder(),
                foregroundColor: palette.inkSoft,
              ),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: palette.surface,
                  borderRadius: BorderRadius.circular(15),
                  border: Border.all(color: palette.line),
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 4, 8, 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.difference_outlined,
                        size: 15,
                        color: palette.edit,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        label,
                        key: ValueKey(
                          'turn-changes-label-' + widget.ref.seq.toString(),
                        ),
                        style: TextStyle(fontSize: 12, color: palette.inkSoft),
                      ),
                      if (live != null) ...[
                        const SizedBox(width: 6),
                        _Counts(added: live.added, deleted: live.deleted),
                      ],
                      if (source != null) ...[
                        const SizedBox(width: 2),
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 16,
                          color: palette.inkFaint,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _Counts extends StatelessWidget {
  const _Counts({required this.added, required this.deleted});
  final int added, deleted;

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    const figures = [FontFeature.tabularFigures()];
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '+' + added.toString(),
          style: TextStyle(
            fontSize: 12,
            color: palette.good,
            fontFeatures: figures,
          ),
        ),
        const SizedBox(width: 4),
        Text(
          '−' + deleted.toString(),
          style: TextStyle(
            fontSize: 12,
            color: palette.bad,
            fontFeatures: figures,
          ),
        ),
      ],
    );
  }
}

Future<void> showTurnChangesSheet(
  BuildContext context, {
  required WorkspaceChangesRef ref,
  required TurnChangesSource source,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: DshPalette.of(context).paperDeep,
    constraints: BoxConstraints(
      maxHeight: MediaQuery.sizeOf(context).height * .88,
    ),
    builder: (_) => TurnChangesSheet(ref: ref, source: source),
  );
}

/// The files one turn changed, and a selected file's comparison.
class TurnChangesSheet extends StatefulWidget {
  const TurnChangesSheet({super.key, required this.ref, required this.source});

  final WorkspaceChangesRef ref;
  final TurnChangesSource source;

  @override
  State<TurnChangesSheet> createState() => _TurnChangesSheetState();
}

class _TurnChangesSheetState extends State<TurnChangesSheet> {
  late Future<TurnChangesView> _view = widget.source.load(widget.ref);
  int? _open;
  Future<FileComparison?>? _comparison;

  void _select(int index) => setState(() {
    _open = index;
    _comparison = widget.source.compare(widget.ref, index);
  });

  void _back() => setState(() {
    _open = null;
    _comparison = null;
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      child: FutureBuilder<TurnChangesView>(
        future: _view,
        builder: (context, snapshot) {
          final view = snapshot.data;
          if (snapshot.hasError) {
            return _Frame(
              title: '本回合改动',
              children: [
                _Message(
                  key: const ValueKey('turn-changes-error'),
                  text: '读取改动失败',
                  action: TextButton(
                    onPressed: () => setState(() {
                      _view = widget.source.load(widget.ref);
                    }),
                    child: const Text('重试'),
                  ),
                ),
              ],
            );
          }
          if (view == null) {
            return const _Frame(
              title: '本回合改动',
              children: [
                Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: CircularProgressIndicator()),
                ),
              ],
            );
          }
          final live = view.live;
          final open = _open;
          if (live != null && open != null && open < live.files.length) {
            return _DiffPane(
              file: live.files[open],
              comparison: _comparison!,
              onBack: _back,
            );
          }
          if (live != null) {
            return _Frame(
              title: '本回合改动',
              subtitle:
                  '共 ' +
                  live.total.toString() +
                  ' 个文件 · +' +
                  live.added.toString() +
                  ' −' +
                  live.deleted.toString(),
              children: [
                for (var i = 0; i < live.files.length; i++)
                  _FileRow(
                    key: ValueKey('turn-changes-file-' + i.toString()),
                    path: live.files[i].display,
                    trailing: live.files[i].binary
                        ? _Tag('二进制')
                        : live.files[i].oversized
                        ? _Tag('过大')
                        : _Counts(
                            added: live.files[i].added,
                            deleted: live.files[i].deleted,
                          ),
                    onTap: () => _select(i),
                  ),
                if (live.truncated)
                  _Note(
                    '另有 ' +
                        (live.total - live.files.length).toString() +
                        ' 个文件未列出',
                  ),
              ],
            );
          }
          return _Frame(
            title: '本回合改动',
            subtitle: '逐行差异只在引擎本次运行期间保留',
            children: [
              if (view.recorded.isEmpty)
                const _Message(
                  key: ValueKey('turn-changes-expired'),
                  text: '这一回合的改动明细已不在引擎中，也没有撤回快照记录',
                )
              else ...[
                _Note(
                  '以下是撤回快照记录的文件',
                  key: const ValueKey('turn-changes-recorded'),
                ),
                for (final file in view.recorded)
                  _FileRow(
                    key: ValueKey('turn-changes-recorded-' + file.path),
                    path: file.path,
                    trailing: _Tag(switch (file.status) {
                      RecordedFileStatus.created => '新建',
                      RecordedFileStatus.modified => '修改',
                      RecordedFileStatus.deleted => '删除',
                    }),
                  ),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _Frame extends StatelessWidget {
  const _Frame({required this.title, this.subtitle, required this.children});

  final String title;
  final String? subtitle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetHeader(
          title: title,
          subtitle: subtitle,
          onClose: () => Navigator.of(context).pop(),
        ),
        Flexible(child: ListView(shrinkWrap: true, children: children)),
      ],
    );
  }
}

class _FileRow extends StatelessWidget {
  const _FileRow({
    super.key,
    required this.path,
    required this.trailing,
    this.onTap,
  });

  final String path;
  final Widget trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        child: Row(
          children: [
            Expanded(
              child: Text(
                path,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: palette.ink,
                  fontSize: 13.5,
                  fontFamily: 'monospace',
                ),
              ),
            ),
            const SizedBox(width: 10),
            trailing,
            if (onTap != null)
              Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: palette.inkFaint,
              ),
          ],
        ),
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    return Text(text, style: TextStyle(color: palette.inkSoft, fontSize: 12));
  }
}

class _Note extends StatelessWidget {
  const _Note(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      child: Text(
        text,
        style: TextStyle(color: palette.inkFaint, fontSize: 12, height: 1.4),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({super.key, required this.text, this.action});
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 18),
      child: Column(
        children: [
          Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(color: palette.inkSoft, fontSize: 13.5),
          ),
          ?action,
        ],
      ),
    );
  }
}

/// One file's comparison, as unified hunks with line numbers.
class _DiffPane extends StatelessWidget {
  const _DiffPane({
    required this.file,
    required this.comparison,
    required this.onBack,
  });

  final ChangedFile file;
  final Future<FileComparison?> comparison;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            IconButton(
              key: const ValueKey('turn-changes-back'),
              tooltip: '返回文件列表',
              onPressed: onBack,
              icon: const Icon(Icons.arrow_back_rounded),
            ),
            Expanded(
              child: Text(
                file.display,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: palette.ink,
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                  fontFamily: 'monospace',
                ),
              ),
            ),
            _Counts(added: file.added, deleted: file.deleted),
            const SizedBox(width: 8),
          ],
        ),
        const SizedBox(height: 6),
        Flexible(
          child: FutureBuilder<FileComparison?>(
            future: comparison,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return const _Message(
                  key: ValueKey('turn-changes-diff-error'),
                  text: '读取差异失败',
                );
              }
              if (snapshot.connectionState != ConnectionState.done) {
                return const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: CircularProgressIndicator()),
                );
              }
              final diff = snapshot.data;
              if (diff == null) {
                return const _Message(
                  key: ValueKey('turn-changes-diff-gone'),
                  text: '这份差异已不在引擎中',
                );
              }
              switch (diff.kind) {
                case FileComparisonKind.binary:
                  return const _Message(text: '二进制文件，不显示差异');
                case FileComparisonKind.oversized:
                  return const _Message(text: '文件过大，不显示差异');
                case FileComparisonKind.text:
                  return _Hunks(diff: diff);
              }
            },
          ),
        ),
      ],
    );
  }
}

class _Hunks extends StatelessWidget {
  const _Hunks({required this.diff});
  final FileComparison diff;

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    final notes = [
      if (!diff.existedBefore) '新建的文件',
      if (!diff.existsAfter) '已删除的文件',
      if (diff.coarse) '差异计算超时，按整段替换显示',
    ];
    final mono = TextStyle(
      fontFamily: 'monospace',
      fontSize: 12,
      height: 1.45,
      color: palette.ink,
    );
    final gutter = mono.copyWith(color: palette.inkFaint);
    return DecoratedBox(
      key: const ValueKey('turn-changes-diff'),
      decoration: BoxDecoration(
        color: palette.terminal.withValues(alpha: .08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.line),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: 6),
          children: [
            for (final note in notes) _Note(note),
            for (final hunk in diff.hunks) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 4, 10, 2),
                child: Text(
                  '@@ −' +
                      hunk.oldStart.toString() +
                      ',' +
                      hunk.oldLines.toString() +
                      ' +' +
                      hunk.newStart.toString() +
                      ',' +
                      hunk.newLines.toString() +
                      ' @@',
                  style: gutter,
                ),
              ),
              for (final line in hunk.numbered)
                Container(
                  color: switch (line.kind) {
                    DiffLineKind.added => palette.good.withValues(alpha: .14),
                    DiffLineKind.deleted => palette.bad.withValues(alpha: .14),
                    DiffLineKind.context => null,
                  },
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 34,
                        child: Text(
                          (line.newNumber ?? line.oldNumber).toString(),
                          textAlign: TextAlign.right,
                          style: gutter,
                        ),
                      ),
                      SizedBox(
                        width: 16,
                        child: Text(
                          switch (line.kind) {
                            DiffLineKind.added => '+',
                            DiffLineKind.deleted => '−',
                            DiffLineKind.context => '',
                          },
                          textAlign: TextAlign.center,
                          style: gutter,
                        ),
                      ),
                      Expanded(child: Text(line.text, style: mono)),
                    ],
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
