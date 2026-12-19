import 'package:material_ui/material_ui.dart';

import '../model/composer_model.dart';
import '../state/chat_controller.dart';
import '../theme/display_scale.dart';
import '../theme/dsh_theme.dart';
import 'glass_panel.dart';
import 'interaction_haptics.dart';
import 'sheet_chrome.dart';
import 'design/dsh_floating_panel.dart';
import '../theme/dsh_tokens.dart';

/// The engine's model catalog, one collapsible section per provider group.
///
/// A catalog without groups (the fixture) is listed flat. The group holding
/// the chosen model starts open; with no choice yet, the first one does.
class ModelGroupList extends StatefulWidget {
  const ModelGroupList({
    super.key,
    required this.controller,
    required this.onPick,
    required this.header,
    this.footer,
    this.source,
  });

  final ChatController controller;
  final ValueChanged<ComposerModel> onPick;
  final Widget header;
  final Widget? footer;
  final OfficialModelSource? source;

  @override
  State<ModelGroupList> createState() => _ModelGroupListState();
}

class _ModelGroupListState extends State<ModelGroupList> {
  final _search = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  late final Set<String> _open = {
    if (_groups.isNotEmpty)
      _groups
              .where(
                (group) => group.models.any(
                  (model) => model.id == widget.controller.selectedModelId,
                ),
              )
              .firstOrNull
              ?.id ??
          _groups.first.id,
  };

  List<({String id, String name, List<ComposerModel> models})> get _groups {
    if (widget.source != null) return const [];
    final groups = <String, List<ComposerModel>>{};
    for (final model in widget.controller.models) {
      final name = model.group;
      if (name == null) return const [];
      groups.putIfAbsent(model.providerId ?? name, () => []).add(model);
    }
    return [
      for (final entry in groups.entries)
        (id: entry.key, name: entry.value.first.group!, models: entry.value),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final groups = _groups;
    final palette = DshPalette.of(context);
    final source = widget.source;
    final all = source == null
        ? widget.controller.models
        : widget.controller.models.where((m) => m.providerId == source.id).toList();
    final searching = _query.isNotEmpty;
    final matches = searching
        ? all
              .where(
                (model) => [
                  model.label,
                  model.id,
                  ?model.group,
                ].any((value) => value.toLowerCase().contains(_query)),
              )
              .toList()
        : all;
    return CustomScrollView(
      shrinkWrap: true,
      primary: false,
      slivers: [
        SliverToBoxAdapter(child: widget.header),
        if (groups.isNotEmpty || all.length > 5)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: TextField(
                key: const ValueKey('model-search'),
                controller: _search,
                onChanged: (value) =>
                    setState(() => _query = value.trim().toLowerCase()),
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  hintText: '搜索模型或服务商',
                  prefixIcon: const Icon(Icons.search_rounded),
                  suffixIcon: _search.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: '清空搜索',
                          icon: const Icon(Icons.close_rounded),
                          onPressed: () => setState(() {
                            _search.clear();
                            _query = '';
                          }),
                        ),
                  filled: true,
                  fillColor: palette.ink.withValues(alpha: .05),
                  border: OutlineInputBorder(
                    borderSide: BorderSide.none,
                    borderRadius: BorderRadius.circular(
                      DshTokens.of(context).radius.sm,
                    ),
                  ),
                ),
              ),
            ),
          ),
        if (matches.isEmpty)
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.all(20),
              child: Center(child: Text('没有匹配的模型')),
            ),
          )
        else if (searching || groups.isEmpty)
          SliverList.builder(
            itemCount: matches.length,
            itemBuilder: (_, index) =>
                _row(matches[index], showGroup: searching),
          )
        else
          for (final group in groups) ...[
            SliverToBoxAdapter(
              child: _GroupHeader(
                key: ValueKey('model-group-' + group.id),
                name: group.name,
                count: group.models.length,
                chosen: group.models
                    .where((m) => m.id == widget.controller.selectedModelId)
                    .firstOrNull
                    ?.label,
                open: _open.contains(group.id),
                // Browsing a group is not an outcome, so it stays silent.
                onTap: () => setState(() {
                  if (!_open.remove(group.id)) _open.add(group.id);
                }),
              ),
            ),
            if (_open.contains(group.id))
              SliverPadding(
                key: ValueKey('model-group-rows-' + group.id),
                padding: const EdgeInsets.only(left: 10, bottom: 6),
                sliver: SliverList.builder(
                  itemCount: group.models.length,
                  itemBuilder: (_, index) => DecoratedBox(
                    decoration: BoxDecoration(
                      border: Border(
                        left: BorderSide(color: palette.line, width: 1.5),
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: _row(group.models[index]),
                    ),
                  ),
                ),
              ),
          ],
        if (!searching && widget.footer != null)
          SliverToBoxAdapter(child: widget.footer),
      ],
    );
  }

  Widget _row(ComposerModel model, {bool showGroup = false}) {
    final controller = widget.controller;
    final selected = controller.selectedModelId == model.id;
    final palette = DshPalette.of(context);
    Widget? trailing;
    if (model.efforts.isNotEmpty) {
      final current = selected
          ? effortFor(model, controller.selectedReasoningEffort)
          : null;
      trailing = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (current != null)
            StatusPill(
              label: current.label,
              color: effortColor(palette, model, current.id),
            )
          else if (selected)
            Icon(Icons.check_circle_rounded, size: 20, color: palette.sendBlue),
          Icon(Icons.chevron_right_rounded, color: palette.inkFaint),
        ],
      );
    }
    return KeyedSubtree(
      key: ValueKey('model-row-' + model.id),
      child: SheetChoice(
        key: ValueKey('model-option-' + model.id),
        title: model.label,
        detail: showGroup ? model.group : null,
        selected: selected,
        trailing: trailing,
        onTap: () {
          InteractionHaptics.optionChosen();
          widget.onPick(model);
        },
      ),
    );
  }
}

class _GroupHeader extends StatelessWidget {
  const _GroupHeader({
    super.key,
    required this.name,
    required this.count,
    required this.chosen,
    required this.open,
    required this.onTap,
  });

  final String name;
  final int count;
  final String? chosen;
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(DshTokens.of(context).radius.sm),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minHeight: DshDisplayScope.targetSize(context).height,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
          child: Row(
            children: [
              Expanded(
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: name,
                        style: TextStyle(
                          color: palette.ink,
                          fontSize: DshTokens.of(context).text.body,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      TextSpan(
                        text: '  ' + count.toString() + ' 个模型',
                        style: TextStyle(
                          color: palette.inkFaint,
                          fontSize: DshTokens.of(context).text.meta,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (!open && chosen != null)
                Flexible(
                  child: Text(
                    chosen!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: palette.sendBlue,
                      fontSize: DshTokens.of(context).text.meta,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              AnimatedRotation(
                turns: open ? .5 : 0,
                duration: DshTokens.of(context).motion.base,
                child: Icon(Icons.expand_more_rounded, color: palette.inkSoft),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One row of a picker sheet: a title, an optional explanation, and a mark
/// for the current choice.
class SheetChoice extends StatefulWidget {
  const SheetChoice({
    super.key,
    required this.title,
    required this.selected,
    required this.onTap,
    this.detail,
    this.leading,
    this.trailing,
  });
  final String title;
  final String? detail;
  final bool selected;
  final VoidCallback? onTap;
  final Widget? leading, trailing;

  @override
  State<SheetChoice> createState() => _SheetChoiceState();
}

/// The row sinks a little under the finger and its selected tint fades in
/// and out instead of snapping.
class _SheetChoiceState extends State<SheetChoice> {
  bool _pressed = false;

  void _press(bool value) {
    if (_pressed != value && widget.onTap != null) {
      setState(() => _pressed = value);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    final selected = widget.selected;
    final title = widget.title, detail = widget.detail;
    final leading = widget.leading, trailing = widget.trailing;
    final onTap = widget.onTap;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Listener(
        onPointerDown: (_) => _press(true),
        onPointerUp: (_) => _press(false),
        onPointerCancel: (_) => _press(false),
        child: AnimatedScale(
          scale: _pressed ? .975 : 1,
          duration: DshTokens.of(context).motion.fast,
          curve: DshTokens.of(context).motion.enter,
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: selected ? 1 : 0),
            duration: DshTokens.of(context).motion.base,
            curve: DshTokens.of(context).motion.enter,
            builder: (context, t, child) => Material(
              color: Color.lerp(
                palette.ink.withValues(alpha: .03),
                palette.sendBlue.withValues(alpha: .08),
                t,
              ),
              shape: DshPanelShape.row.copyWith(
                side: BorderSide(
                  color: palette.sendBlue.withValues(alpha: .35 * t),
                ),
              ),
              child: child,
            ),
            child: ListTile(
              selected: selected,
              enabled: onTap != null,
              leading: leading,
              selectedColor: palette.ink,
              onTap: onTap,
              shape: DshPanelShape.row,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 6,
              ),
              title: Text(
                title,
                style: TextStyle(
                  fontSize: DshTokens.of(context).text.cardTitle,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: palette.ink,
                ),
              ),
              subtitle: detail == null
                  ? null
                  : Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Text(
                        detail,
                        style: TextStyle(
                          color: palette.inkSoft,
                          fontSize: DshTokens.of(context).text.label,
                          height: 1.5,
                        ),
                      ),
                    ),
              trailing:
                  trailing ??
                  Icon(
                    selected
                        ? Icons.check_circle_rounded
                        : Icons.circle_outlined,
                    size: selected ? 22 : 18,
                    color: selected ? palette.sendBlue : palette.inkFaint,
                  ),
            ),
          ),
        ),
      ),
    );
  }
}

/// [duration], or nothing when the person asked the system for less motion.
Duration motion(BuildContext context, Duration duration) =>
    MediaQuery.disableAnimationsOf(context) ? Duration.zero : duration;

ComposerModelEffort? effortFor(ComposerModel model, String? id) => model.efforts
    .where((effort) => effort.id == (id ?? model.defaultEffort))
    .firstOrNull;

/// The level's place from the lightest (0) to the strongest (1), in the
/// order the engine lists the efforts.
double _position(ComposerModel model, String id) {
  final index = model.efforts.indexWhere((effort) => effort.id == id);
  return model.efforts.length < 2 || index < 0
      ? .5
      : index / (model.efforts.length - 1);
}

/// Lighter levels read green, the middle blue, then violet, the strongest
/// amber, so the colour alone says how hard the model will think.
Color effortColor(DshColors palette, ComposerModel model, String id) {
  final stops = [palette.good, palette.sendBlue, palette.thought, palette.warn];
  final t = _position(model, id) * (stops.length - 1);
  final low = t.floor().clamp(0, stops.length - 2);
  return Color.lerp(stops[low], stops[low + 1], t - low)!;
}

String effortHint(ComposerModel model, String id) {
  final t = _position(model, id);
  if (model.efforts.length < 2) return '该模型只提供这一档';
  if (t == 0) return '响应最快，消耗最少';
  if (t == 1) return '思考最充分，耗时与消耗最多';
  return t <= .5 ? '速度与深度均衡' : '更深入地思考，适合复杂任务';
}

/// A compact card that tunes the reasoning effort of [model] after it was
/// chosen. It floats just above [anchor] (the composer) when that is known,
/// each move takes effect at once, and tapping outside puts it away.
Future<void> showEffortSheet(
  BuildContext anchor,
  ChatController controller,
  ComposerModel model, {
  VoidCallback? onModels,
}) {
  final screen = MediaQuery.sizeOf(anchor);
  final box = anchor.findRenderObject();
  // Above the composer when it is known; otherwise above the bottom edge.
  var rect = Rect.fromLTWH(12, screen.height - 104, screen.width - 24, 0);
  if (box is RenderBox && box.hasSize && box.attached) {
    final origin = box.localToGlobal(Offset.zero);
    if (origin.dy > screen.height * .4) rect = origin & box.size;
  }
  return showDshFloatingPanel<void>(
    anchor,
    anchor: rect,
    side: DshPanelSide.above,
    builder: (dialogContext) => KeyedSubtree(
      key: const ValueKey('effort-sheet'),
      child: AnimatedBuilder(
        animation: controller,
        builder: (context, _) => EffortSlider(
          model: model,
          chosen: controller.selectedModelId == model.id
              ? controller.selectedReasoningEffort
              : null,
          onChanged: (id) =>
              controller.selectModel(model.id, reasoningEffort: id),
          onModels: onModels == null
              ? null
              : () {
                  Navigator.of(dialogContext).pop();
                  onModels();
                },
        ),
      ),
    ),
  );
}

/// The effort control: the model and the current level on top, then one
/// thick stepped track whose filled part takes the level's colour.
class EffortSlider extends StatelessWidget {
  const EffortSlider({
    super.key,
    required this.model,
    required this.chosen,
    required this.onChanged,
    this.onModels,
  });

  final ComposerModel model;

  /// The explicit choice; null means the engine default.
  final String? chosen;
  final ValueChanged<String> onChanged;

  /// Goes back to the model list.
  final VoidCallback? onModels;

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    final efforts = model.efforts;
    final current = effortFor(model, chosen);
    final target = current == null
        ? palette.inkSoft
        : effortColor(palette, model, current.id);
    final index = current == null
        ? ((efforts.length - 1) ~/ 2).toDouble()
        : efforts.indexOf(current).toDouble();
    final base = DefaultTextStyle.of(context).style;
    final label = current?.label ?? '默认';
    final hint = current == null ? '由引擎决定推理强度' : effortHint(model, current.id);
    // The level colour glides from one level to the next instead of snapping.
    return TweenAnimationBuilder<Color?>(
      tween: ColorTween(end: target),
      duration: DshTokens.of(context).motion.base,
      curve: DshTokens.of(context).motion.enter,
      builder: (context, animated, _) => _body(
        context,
        palette,
        base,
        current,
        animated ?? target,
        index,
        label,
        hint,
      ),
    );
  }

  Widget _body(
    BuildContext context,
    DshColors palette,
    TextStyle base,
    ComposerModelEffort? current,
    Color color,
    double index,
    String label,
    String hint,
  ) {
    final efforts = model.efforts;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            key: const ValueKey('effort-models'),
            onTap: onModels,
            borderRadius: BorderRadius.circular(
              DshTokens.of(context).radius.sm,
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: DshDisplayScope.targetSize(context).height,
              ),
              child: Row(
                children: [
                  const SizedBox(width: 2),
                  Expanded(
                    child: Row(
                      children: [
                        Flexible(
                          child: Text(
                            model.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: base.copyWith(
                              color: palette.ink,
                              fontSize: DshTokens.of(context).text.cardTitle,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        AnimatedContainer(
                          duration: DshTokens.of(context).motion.fast,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: color.withValues(alpha: .14),
                            borderRadius: BorderRadius.circular(
                              DshTokens.of(context).radius.pill,
                            ),
                          ),
                          // The new level name pops in over the old one.
                          child: AnimatedSwitcher(
                            duration: DshTokens.of(context).motion.base,
                            switchInCurve: DshTokens.of(context).motion.settle,
                            switchOutCurve: DshTokens.of(context).motion.exit,
                            transitionBuilder: (child, animation) =>
                                FadeTransition(
                                  opacity: animation,
                                  child: ScaleTransition(
                                    scale: Tween(
                                      begin: .7,
                                      end: 1.0,
                                    ).animate(animation),
                                    child: child,
                                  ),
                                ),
                            child: KeyedSubtree(
                              key: ValueKey('effort-tag-' + label),
                              child: Text(
                                label,
                                key: const ValueKey('effort-current'),
                                style: base.copyWith(
                                  color: color,
                                  fontSize: DshTokens.of(context).text.label,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                        ),
                        if (current != null && chosen == null) ...[
                          const SizedBox(width: 6),
                          Text(
                            '引擎默认',
                            style: base.copyWith(
                              color: palette.inkFaint,
                              fontSize: DshTokens.of(context).text.meta,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (onModels != null)
                    Icon(Icons.chevron_right_rounded, color: palette.inkFaint),
                ],
              ),
            ),
          ),
          if (efforts.length > 1)
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 30,
                trackShape: const RoundedRectSliderTrackShape(),
                activeTrackColor: color,
                inactiveTrackColor: palette.ink.withValues(alpha: .09),
                thumbColor: Colors.white,
                thumbShape: const RoundSliderThumbShape(
                  enabledThumbRadius: 15,
                  elevation: 3,
                  pressedElevation: 6,
                ),
                overlayColor: color.withValues(alpha: .12),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 24),
                tickMarkShape: const RoundSliderTickMarkShape(
                  tickMarkRadius: 3,
                ),
                activeTickMarkColor: Colors.white.withValues(alpha: .75),
                inactiveTickMarkColor: palette.inkFaint.withValues(alpha: .7),
                valueIndicatorColor: color,
                valueIndicatorTextStyle: base.copyWith(
                  color: Colors.white,
                  fontSize: DshTokens.of(context).text.meta,
                  fontWeight: FontWeight.w700,
                ),
                showValueIndicator: ShowValueIndicator.onDrag,
              ),
              child: Slider(
                key: const ValueKey('effort-slider'),
                value: index,
                min: 0,
                max: (efforts.length - 1).toDouble(),
                divisions: efforts.length - 1,
                label: current?.label,
                onChanged: (value) {
                  final next = efforts[value.round()].id;
                  // A stepped slider reports only a change of level, so this
                  // ticks once per level crossed, never per pixel of the drag.
                  InteractionHaptics.effortStepped();
                  if (next != chosen) onChanged(next);
                },
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(left: 2, right: 6),
            child: AnimatedSwitcher(
              duration: DshTokens.of(context).motion.base,
              layoutBuilder: (current, previous) => Stack(
                alignment: Alignment.centerLeft,
                children: [...previous, ?current],
              ),
              transitionBuilder: (child, animation) => FadeTransition(
                opacity: animation,
                child: SlideTransition(
                  position: Tween(
                    begin: const Offset(0, .25),
                    end: Offset.zero,
                  ).animate(animation),
                  child: child,
                ),
              ),
              child: Text(
                hint,
                key: ValueKey('effort-hint-' + hint),
                style: base.copyWith(
                  color: palette.inkSoft,
                  fontSize: DshTokens.of(context).text.meta,
                  height: 1.4,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
