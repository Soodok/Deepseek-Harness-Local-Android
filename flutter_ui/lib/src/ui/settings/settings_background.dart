import 'dart:typed_data';
import 'dart:ui' show ImageFilter, TileMode;

import 'package:material_ui/material_ui.dart';

import '../../bridge/host_bridge.dart';
import 'settings_scope.dart';

class SettingsBackgroundController extends ChangeNotifier {
  Uint8List? photo;
  int alpha = 100;
  int blur = 0;
  bool supported = false;
  bool busy = false;
  bool _disposed = false;

  Future<bool> run(String action, [Map<String, Object?>? data]) async {
    if (busy || _disposed) return false;
    busy = true;
    notifyListeners();
    final result = await HostBridge.settingsBackground(action, data);
    if (_disposed) return false;
    busy = false;
    if (result != null && result['cancelled'] != true) {
      supported = true;
      if (action == 'Get' || action == 'Pick' || action == 'Clear') {
        final image = result['photo'];
        photo = image is Uint8List ? image : null;
      }
      final savedAlpha = result['alpha'];
      final savedBlur = result['blur'];
      if (savedAlpha is int) alpha = savedAlpha.clamp(0, 100);
      if (savedBlur is int) blur = savedBlur.clamp(0, 75);
    }
    notifyListeners();
    return result != null;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

class SettingsBackdrop extends StatelessWidget {
  const SettingsBackdrop({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final background = SettingsScope.preferencesOf(context)?.background;
    if (background == null || MediaQuery.highContrastOf(context)) return child;
    return ListenableBuilder(
      listenable: background,
      child: child,
      builder: (context, child) => Stack(
        fit: StackFit.passthrough,
        children: [
          if (background.photo != null && background.alpha > 0)
            Positioned.fill(
              child: IgnorePointer(
                child: SettingsBackgroundImage(
                  key: const ValueKey('settings-background-layer'),
                  background: background,
                  alpha: background.alpha / 100 * .24,
                ),
              ),
            ),
          child!,
        ],
      ),
    );
  }
}

class SettingsBackgroundImage extends StatelessWidget {
  const SettingsBackgroundImage({
    super.key,
    required this.background,
    required this.alpha,
  });

  final SettingsBackgroundController background;
  final double alpha;

  @override
  Widget build(BuildContext context) {
    final image = Image.memory(
      background.photo!,
      fit: BoxFit.cover,
      excludeFromSemantics: true,
      errorBuilder: (_, _, _) => const SizedBox.shrink(),
    );
    final sigma = background.blur / 6;
    return ClipRect(
      child: Opacity(
        opacity: alpha,
        child: sigma == 0
            ? image
            : ImageFiltered(
                imageFilter: ImageFilter.blur(
                  sigmaX: sigma,
                  sigmaY: sigma,
                  tileMode: TileMode.clamp,
                ),
                child: image,
              ),
      ),
    );
  }
}
