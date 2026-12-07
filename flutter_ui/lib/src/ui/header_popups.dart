import 'package:material_ui/material_ui.dart';

import '../theme/dsh_theme.dart';
import 'header_cards.dart';

/// What [showHeaderCardList] answers when its last row, "编辑卡片", is tapped.
const headerEditChoice = 'edit';

/// A sheet pinned under the header, as wide as it. A route, so an outside tap
/// and the back button close it without the shell having to track it.
Future<T?> showUnderHeader<T>(
  BuildContext context, {
  required Rect anchor,
  required WidgetBuilder builder,
}) {
  final calm = MediaQuery.disableAnimationsOf(context);
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '关闭',
    barrierColor: Colors.transparent,
    transitionDuration: calm
        ? Duration.zero
        : const Duration(milliseconds: 220),
    pageBuilder: (context, _, _) => Stack(
      children: [
        Positioned(
          left: anchor.left,
          width: anchor.width,
          top: anchor.bottom + 6,
          child: ConstrainedBox(
            // A long deck scrolls inside the sheet instead of running off
            // the bottom of the screen.
            constraints: BoxConstraints(
              maxHeight:
                  (MediaQuery.sizeOf(context).height - anchor.bottom - 24)
                      .clamp(120.0, double.infinity),
            ),
            child: Material(
              type: MaterialType.transparency,
              child: builder(context),
            ),
          ),
        ),
      ],
    ),
    transitionBuilder: (context, animation, _, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
      );
      return FadeTransition(
        opacity: curved,
        child: AnimatedBuilder(
          animation: curved,
          builder: (context, child) => Transform.translate(
            offset: Offset(0, -6 * (1 - curved.value)),
            child: child,
          ),
          child: child,
        ),
      );
    },
  );
}

Widget _row(
  DshColors palette, {
  required Key key,
  required IconData icon,
  required String title,
  String trailing = '',
  required VoidCallback onTap,
}) => InkWell(
  key: key,
  borderRadius: BorderRadius.circular(12),
  onTap: onTap,
  child: SizedBox(
    height: 48,
    child: Row(
      children: [
        const SizedBox(width: 10),
        Icon(icon, size: 18, color: palette.inkSoft),
        const SizedBox(width: 10),
        Text(title, style: TextStyle(fontSize: 14.5, color: palette.ink)),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            trailing,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.end,
            style: TextStyle(fontSize: 12.5, color: palette.inkFaint),
          ),
        ),
        const SizedBox(width: 10),
      ],
    ),
  ),
);

/// A card in the two-column list: the kind on top, the face text below, so a
/// half-width cell still says what the card does.
Widget _tile(
  DshColors palette, {
  required Key key,
  required IconData icon,
  required String title,
  required String label,
  required VoidCallback onTap,
}) => InkWell(
  key: key,
  borderRadius: BorderRadius.circular(12),
  onTap: onTap,
  child: SizedBox(
    height: 56,
    child: Row(
      children: [
        const SizedBox(width: 10),
        Icon(icon, size: 18, color: palette.inkSoft),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 14, color: palette.ink),
              ),
              // A label that only repeats the kind adds nothing.
              if (label.isNotEmpty && label != title)
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: palette.inkFaint),
                ),
            ],
          ),
        ),
        const SizedBox(width: 6),
      ],
    ),
  ),
);

/// Above this many cards the list switches to two columns, so a deck the
/// person filled up still fits on one screen.
const headerListSingleColumnMax = 6;

/// Every card in the deck as a row, then "编辑卡片". Resolves to the tapped
/// card's id, [headerEditChoice], or null when dismissed. A long deck is laid
/// out in two columns when the sheet is wide enough for them.
Future<String?> showHeaderCardList(
  BuildContext context, {
  required List<HeaderCard> cards,
  required Rect anchor,
}) => showUnderHeader<String>(
  context,
  anchor: anchor,
  builder: (context) {
    final palette = DshPalette.of(context);
    final twoColumns =
        cards.length > headerListSingleColumnMax && anchor.width >= 300;
    Widget cell(HeaderCard card) => _tile(
      palette,
      key: ValueKey('header-row-${card.id}'),
      icon: card.icon,
      title: card.title,
      label: card.label,
      onTap: () => Navigator.of(context).pop(card.id),
    );
    return Container(
      key: const ValueKey('header-card-list'),
      decoration: BoxDecoration(
        color: palette.surfaceRaised,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: palette.line),
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (twoColumns)
              for (var i = 0; i < cards.length; i += 2)
                Row(
                  children: [
                    Expanded(child: cell(cards[i])),
                    const SizedBox(width: 4),
                    Expanded(
                      child: i + 1 < cards.length
                          ? cell(cards[i + 1])
                          : const SizedBox.shrink(),
                    ),
                  ],
                )
            else
              for (final card in cards)
                _row(
                  palette,
                  key: ValueKey('header-row-${card.id}'),
                  icon: card.icon,
                  title: card.title,
                  // A label that only repeats the kind adds nothing.
                  trailing: card.label == card.title ? '' : card.label,
                  onTap: () => Navigator.of(context).pop(card.id),
                ),
            Divider(height: 9, color: palette.line),
            _row(
              palette,
              key: const ValueKey('header-edit'),
              icon: Icons.tune_rounded,
              title: '编辑卡片',
              onTap: () => Navigator.of(context).pop(headerEditChoice),
            ),
          ],
        ),
      ),
    );
  },
);

/// Add, remove, reorder and write prompt cards. Every change is reported to
/// [onChanged] at once; [catalog] lists the cards available for the given
/// prompts on this surface.
Future<void> showHeaderCardEditor(
  BuildContext context, {
  required HeaderLayout layout,
  required List<HeaderCard> Function(List<HeaderPrompt> prompts) catalog,
  required ValueChanged<HeaderLayout> onChanged,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  backgroundColor: Colors.transparent,
  builder: (context) => FractionallySizedBox(
    heightFactor: .86,
    child: _HeaderEditor(
      layout: layout,
      catalog: catalog,
      onChanged: onChanged,
    ),
  ),
);

class _HeaderEditor extends StatefulWidget {
  const _HeaderEditor({
    required this.layout,
    required this.catalog,
    required this.onChanged,
  });

  final HeaderLayout layout;
  final List<HeaderCard> Function(List<HeaderPrompt> prompts) catalog;
  final ValueChanged<HeaderLayout> onChanged;

  @override
  State<_HeaderEditor> createState() => _HeaderEditorState();
}

class _HeaderEditorState extends State<_HeaderEditor> {
  late HeaderLayout _layout = widget.layout;

  void _set(HeaderLayout next) {
    setState(() => _layout = next);
    widget.onChanged(next);
  }

  Future<void> _editPrompt([HeaderPrompt? prompt]) async {
    final result = await showDialog<_PromptResult>(
      context: context,
      builder: (context) => _PromptDialog(prompt: prompt),
    );
    if (result == null || !mounted) return;
    final prompts = [..._layout.prompts];
    final ids = [..._layout.ids];
    if (result.delete) {
      prompts.removeWhere((p) => p.id == prompt!.id);
      ids.remove('prompt:${prompt!.id}');
    } else if (prompt == null) {
      final id = 'p${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
      prompts.add(HeaderPrompt(id: id, title: result.title, text: result.text));
      ids.add('prompt:$id');
    } else {
      final at = prompts.indexWhere((p) => p.id == prompt.id);
      prompts[at] = HeaderPrompt(
        id: prompt.id,
        title: result.title,
        text: result.text,
      );
    }
    _set(
      HeaderLayout(
        ids: ids.isEmpty ? HeaderLayout.defaultIds : ids,
        prompts: prompts,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    final cards = {
      for (final card in widget.catalog(_layout.prompts)) card.id: card,
    };
    final shown = [for (final id in _layout.ids) ?cards[id]];
    final hidden = [
      for (final card in cards.values)
        if (!_layout.ids.contains(card.id)) card,
    ];
    final label = TextStyle(fontSize: 12.5, color: palette.inkFaint);
    Widget heading(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 6),
      child: Text(text, style: label),
    );
    Widget? promptEdit(HeaderCard card) => card.prompt == null
        ? null
        : IconButton(
            key: ValueKey('header-edit-prompt-${card.prompt!.id}'),
            tooltip: '编辑提示词',
            onPressed: () => _editPrompt(card.prompt),
            icon: Icon(Icons.edit_outlined, size: 19, color: palette.inkSoft),
          );
    Widget tile(HeaderCard card, List<Widget> actions, {Key? key}) => Padding(
      key: key,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: SizedBox(
        height: 52,
        child: Row(
          children: [
            const SizedBox(width: 8),
            Icon(card.icon, size: 19, color: palette.inkSoft),
            const SizedBox(width: 12),
            // Named as in the card list: the kind, then the card's own text.
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    card.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 14.5, color: palette.ink),
                  ),
                  if (card.label.isNotEmpty && card.label != card.title)
                    Text(
                      card.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: palette.inkFaint),
                    ),
                ],
              ),
            ),
            ...actions,
          ],
        ),
      ),
    );
    List<Widget> group(String name, Iterable<HeaderCard> group) => [
      if (group.isNotEmpty) heading(name),
      for (final card in group)
        tile(card, [
          ?promptEdit(card),
          IconButton(
            key: ValueKey('header-edit-add-${card.id}'),
            tooltip: '添加',
            onPressed: () =>
                _set(_layout.copyWith(ids: [..._layout.ids, card.id])),
            icon: Icon(
              Icons.add_circle_outline_rounded,
              size: 21,
              color: palette.ice,
            ),
          ),
        ]),
    ];
    return Container(
      key: const ValueKey('header-editor'),
      decoration: BoxDecoration(
        color: palette.surfaceRaised,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
              child: Text(
                '编辑卡片',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                  color: palette.ink,
                ),
              ),
            ),
          ),
          SliverToBoxAdapter(child: heading('已显示 · 拖动排序')),
          SliverReorderableList(
            itemCount: shown.length,
            onReorderItem: (from, to) {
              final ids = [for (final card in shown) card.id];
              ids.insert(to, ids.removeAt(from));
              _set(_layout.copyWith(ids: ids));
            },
            itemBuilder: (context, i) {
              final card = shown[i];
              return Material(
                key: ValueKey('header-edit-shown-${card.id}'),
                type: MaterialType.transparency,
                child: tile(card, [
                  ?promptEdit(card),
                  IconButton(
                    key: ValueKey('header-edit-remove-${card.id}'),
                    tooltip: '移除',
                    onPressed: shown.length < 2
                        ? null
                        : () => _set(
                            _layout.copyWith(
                              ids: [
                                for (final id in _layout.ids)
                                  if (id != card.id) id,
                              ],
                            ),
                          ),
                    icon: Icon(
                      Icons.remove_circle_outline_rounded,
                      size: 21,
                      color: shown.length < 2 ? palette.line : palette.bad,
                    ),
                  ),
                  ReorderableDragStartListener(
                    index: i,
                    child: SizedBox(
                      key: ValueKey('header-edit-drag-${card.id}'),
                      width: 44,
                      height: 48,
                      child: Icon(
                        Icons.drag_handle_rounded,
                        size: 21,
                        color: palette.inkFaint,
                      ),
                    ),
                  ),
                ]),
              );
            },
          ),
          SliverList.list(
            children: [
              ...group(
                '常用',
                hidden.where(
                  (c) =>
                      c.kind != HeaderCardKind.page &&
                      c.kind != HeaderCardKind.prompt,
                ),
              ),
              ...group(
                '设置页面',
                hidden.where((c) => c.kind == HeaderCardKind.page),
              ),
              ...group(
                '提示词',
                hidden.where((c) => c.kind == HeaderCardKind.prompt),
              ),
              if (_layout.prompts.length < HeaderPrompt.maxCount)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  child: OutlinedButton.icon(
                    key: const ValueKey('header-edit-new-prompt'),
                    onPressed: _editPrompt,
                    icon: const Icon(Icons.bolt_rounded, size: 18),
                    label: const Text('新建提示词卡'),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PromptResult {
  const _PromptResult(this.title, this.text) : delete = false;
  const _PromptResult.delete() : title = '', text = '', delete = true;
  final String title, text;
  final bool delete;
}

class _PromptDialog extends StatefulWidget {
  const _PromptDialog({this.prompt});
  final HeaderPrompt? prompt;

  @override
  State<_PromptDialog> createState() => _PromptDialogState();
}

class _PromptDialogState extends State<_PromptDialog> {
  late final _title = TextEditingController(text: widget.prompt?.title);
  late final _text = TextEditingController(text: widget.prompt?.text);

  @override
  void initState() {
    super.initState();
    _title.addListener(_changed);
    _text.addListener(_changed);
  }

  void _changed() => setState(() {});

  @override
  void dispose() {
    _title.dispose();
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final valid =
        _title.text.trim().isNotEmpty &&
        _title.text.trim().runes.length <= HeaderPrompt.maxTitle &&
        _text.text.trim().isNotEmpty &&
        _text.text.runes.length <= HeaderPrompt.maxText;
    return AlertDialog(
      title: Text(widget.prompt == null ? '新建提示词卡' : '编辑提示词卡'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            key: const ValueKey('header-prompt-title'),
            controller: _title,
            maxLength: HeaderPrompt.maxTitle,
            decoration: const InputDecoration(labelText: '名称（显示在卡片上）'),
          ),
          TextField(
            key: const ValueKey('header-prompt-text'),
            controller: _text,
            minLines: 3,
            maxLines: 6,
            maxLength: HeaderPrompt.maxText,
            decoration: const InputDecoration(labelText: '提示词，点卡片时填入输入框'),
          ),
        ],
      ),
      actions: [
        if (widget.prompt != null)
          TextButton(
            key: const ValueKey('header-prompt-delete'),
            onPressed: () =>
                Navigator.of(context).pop(const _PromptResult.delete()),
            child: const Text('删除'),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        TextButton(
          key: const ValueKey('header-prompt-save'),
          onPressed: valid
              ? () =>
                    Navigator.of(context)
                        .pop(_PromptResult(_title.text.trim(), _text.text))
              : null,
          child: const Text('保存'),
        ),
      ],
    );
  }
}
