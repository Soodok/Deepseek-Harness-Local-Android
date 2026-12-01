import 'package:material_ui/material_ui.dart';

import '../../model/settings_model.dart';
import '../../state/settings_controller.dart';
import 'settings_background.dart';

class SettingsScope extends InheritedNotifier<SettingsController> {
  const SettingsScope({
    super.key,
    required SettingsController controller,
    this.indexLayout = SettingsIndexLayout.list,
    this.onIndexLayoutChanged,
    this.background,
    required super.child,
  }) : super(notifier: controller);
  final SettingsIndexLayout indexLayout;
  final ValueChanged<SettingsIndexLayout>? onIndexLayoutChanged;
  final SettingsBackgroundController? background;

  static SettingsScope? preferencesOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SettingsScope>();
  static SettingsController? maybeOf(BuildContext context) =>
      preferencesOf(context)?.notifier;
  static SettingsController of(BuildContext context) => maybeOf(context)!;

  @override
  bool updateShouldNotify(SettingsScope oldWidget) =>
      super.updateShouldNotify(oldWidget) ||
      oldWidget.indexLayout != indexLayout ||
      oldWidget.background != background ||
      (oldWidget.onIndexLayoutChanged == null) !=
          (onIndexLayoutChanged == null);
}
