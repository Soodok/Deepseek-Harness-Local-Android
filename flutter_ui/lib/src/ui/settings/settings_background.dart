import 'dart:typed_data';
import 'dart:ui' show ImageFilter, TileMode;

import 'package:material_ui/material_ui.dart';

import '../../bridge/host_bridge.dart';
import '../../theme/dsh_tokens.dart';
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

/// Blur radius of the settings photo for a stored blur percentage (0–75).
/// The same curve as Android (`CustomVisualPref.blurStrengthOf` → `ImageFx`):
/// percent × 24 / 100 = strength, strength / 3 = sigma, so 50% is σ 4 on
/// both platforms instead of σ 8.3 here and σ 4 there.
double settingsBlurSigma(int percent) => percent.clamp(0, 100) * 24 / 100 / 3;

/// The blur presets both platforms offer (Android `BG_BLUR_PRESETS`).
const settingsBlurPresets = [0, 25, 50, 75];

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
                  // Same meaning as the Android settings: 100 = the photo
                  // fully opaque (it used to top out at 24% here).
                  alpha: background.alpha / 100,
                ),
              ),
            ),
          child!,
        ],
      ),
    );
  }
}

/// The settings background photo. Strength, blur and the photo itself
/// change smoothly: the opacity and blur radius tween (240 ms) instead of
/// jumping, the blur filter stays in the tree at every radius (swapping it in
/// and out remounted the image and flashed), and a new photo cross-fades in.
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
    final motion = DshTokens.of(context).motion;
    final duration = motion.base;
    final photo = background.photo!;
    return ClipRect(
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: alpha),
        duration: duration,
        curve: motion.enter,
        builder: (context, opacity, child) =>
            Opacity(opacity: opacity.clamp(0.0, 1.0), child: child),
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: settingsBlurSigma(background.blur)),
          duration: duration,
          curve: motion.enter,
          builder: (context, sigma, child) => ImageFiltered(
            enabled: sigma > 0.01,
            imageFilter: ImageFilter.blur(
              sigmaX: sigma,
              sigmaY: sigma,
              tileMode: TileMode.clamp,
            ),
            child: child,
          ),
          child: AnimatedSwitcher(
            duration: duration,
            child: Image.memory(
              photo,
              key: ValueKey(identityHashCode(photo)),
              fit: BoxFit.cover,
              width: double.infinity,
              height: double.infinity,
              excludeFromSemantics: true,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => const SizedBox.shrink(),
            ),
          ),
        ),
      ),
    );
  }
}
