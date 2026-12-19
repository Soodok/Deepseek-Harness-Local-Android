import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

class WebPanelShortcut {
  const WebPanelShortcut({
    required this.id,
    required this.label,
    required this.order,
  });

  final String id;
  final String label;
  final int order;
}

abstract interface class WebPanelShortcutProvider {
  Future<List<WebPanelShortcut>> listShortcuts();
  Future<bool> openShortcut(String id);
  Future<WebPanelLayout> readLayout();
  Future<void> saveLayout(WebPanelLayout layout);
}

/// Local presentation only: a saved ID never grants access to a panel.
class WebPanelLayout {
  const WebPanelLayout({this.ids = const [], this.collapsed = false});

  final List<String> ids;
  final bool collapsed;

  List<WebPanelShortcut> arrange(List<WebPanelShortcut> rows) {
    final remaining = {for (final row in rows) row.id: row};
    return [
      for (final id in ids) ?remaining.remove(id),
      ...remaining.values,
    ];
  }
}

class WebPanelShortcutScope extends InheritedWidget {
  const WebPanelShortcutScope({
    super.key,
    required this.provider,
    required super.child,
  });

  final WebPanelShortcutProvider? provider;

  static WebPanelShortcutProvider? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<WebPanelShortcutScope>()
      ?.provider;

  @override
  bool updateShouldNotify(WebPanelShortcutScope oldWidget) =>
      provider != oldWidget.provider;
}

class NativeWebPanelShortcuts implements WebPanelShortcutProvider {
  NativeWebPanelShortcuts({required this.isCurrent});

  final bool Function() isCurrent;
  static const _channel = MethodChannel('app.dsh.mobile/native_chat');
  Set<String> _published = const {};
  int _request = 0;
  bool _opening = false;

  @override
  Future<WebPanelLayout> readLayout() async {
    if (!isCurrent()) return const WebPanelLayout();
    try {
      final raw = await _channel.invokeMethod<Object?>('readWebPanelLayout');
      if (raw case {'ids': List ids, 'collapsed': bool collapsed}) {
        return WebPanelLayout(
          ids: ids.whereType<String>().toList(),
          collapsed: collapsed,
        );
      }
    } on MissingPluginException {
      // Standalone preview.
    } on PlatformException {
      // The local registry remains usable without a custom order.
    }
    return const WebPanelLayout();
  }

  @override
  Future<void> saveLayout(WebPanelLayout layout) async {
    if (!isCurrent()) return;
    try {
      await _channel.invokeMethod<bool>('writeWebPanelLayout', {
        'ids': layout.ids,
        'collapsed': layout.collapsed,
      });
    } on MissingPluginException {
      // Keep the in-memory choice for previews.
    } on PlatformException {
      // Keep this drawer usable even if the Android host is restarting.
    }
  }

  @override
  Future<List<WebPanelShortcut>> listShortcuts() async {
    if (!isCurrent()) return const [];
    final request = ++_request;
    try {
      final raw = await _channel.invokeMethod<Object?>('listWebPanelShortcuts');
      if (request != _request || !isCurrent()) return const [];
      final rows = <WebPanelShortcut>[];
      final ids = <String>{};
      if (raw is List) {
        for (final row in raw) {
          if (row
              case {'id': String id, 'label': String label, 'order': int order}
              when id.isNotEmpty && label.trim().isNotEmpty && ids.add(id)) {
            rows.add(WebPanelShortcut(id: id, label: label, order: order));
          }
        }
      }
      _published = ids;
      rows.sort(
        (a, b) => a.order == b.order
            ? a.id.compareTo(b.id)
            : a.order.compareTo(b.order),
      );
      return rows;
    } on MissingPluginException {
      // Standalone previews have no Android host.
    } on PlatformException {
      // The host may be restarting.
    }
    if (request == _request) _published = const {};
    return const [];
  }

  @override
  Future<bool> openShortcut(String id) async {
    if (!isCurrent() || _opening || !_published.contains(id)) return false;
    _opening = true;
    try {
      final opened = await _channel.invokeMethod<bool>('openWebPanelShortcut', {
        'id': id,
      });
      return isCurrent() && opened == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } finally {
      _opening = false;
    }
  }
}
