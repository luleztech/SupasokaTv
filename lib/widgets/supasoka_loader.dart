import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supasoka/theme/brand_palette.dart';
import 'package:supasoka/widgets/supasoka_spinning_logo.dart';

/// App-wide "reload with the splash" controller.
///
/// Wrap any refresh/reload in [AppLoader.run]: the splash logo (S + spinning 3D
/// ball) fades in over the whole app, [task] runs while it is visible, and the
/// overlay fades out once the work is done.
///
/// * [minimum] keeps the effect on screen long enough to be seen on fast loads.
/// * [maxWait] stops a slow/offline request from locking the UI; the task keeps
///   running in the background and the screen updates when it completes.
class AppLoader extends ChangeNotifier {
  AppLoader._();

  static final AppLoader instance = AppLoader._();

  int _active = 0;

  /// True while at least one [run] call is in flight.
  bool get visible => _active > 0;

  /// [showAfter]: only reveal the overlay if the task is still running after this
  /// delay — fast operations never flash it (use with `minimum: Duration.zero`).
  static Future<void> run(
    Future<void> Function() task, {
    Duration minimum = const Duration(milliseconds: 900),
    Duration maxWait = const Duration(seconds: 7),
    Duration showAfter = Duration.zero,
  }) async {
    final loader = instance;

    var shown = false;
    void show() {
      if (shown) return;
      shown = true;
      loader._active++;
      loader.notifyListeners();
    }

    Timer? showTimer;
    if (showAfter <= Duration.zero) {
      show();
    } else {
      showTimer = Timer(showAfter, show);
    }

    final clock = Stopwatch()..start();
    final cap = Completer<void>();
    final capTimer = Timer(maxWait, () {
      if (!cap.isCompleted) cap.complete();
    });
    Object? error;
    StackTrace? stack;
    try {
      // Whichever comes first: the work finishing, or we stop waiting for it.
      await Future.any<void>([task(), cap.future]);
    } catch (e, st) {
      error = e;
      stack = st;
    } finally {
      capTimer.cancel();
    }

    // Keep the effect visible long enough to be seen on fast loads.
    final remaining = minimum - clock.elapsed;
    if (remaining > Duration.zero) {
      await Future<void>.delayed(remaining);
    }

    showTimer?.cancel();
    if (shown) {
      loader._active = loader._active > 0 ? loader._active - 1 : 0;
      loader.notifyListeners();
    }

    if (error != null) Error.throwWithStackTrace(error, stack!);
  }
}

/// Full-screen splash-style loading layer. Mount once, above the Navigator
/// (see `MaterialApp.builder`), so it covers every screen and pushed route.
class AppLoaderOverlay extends StatelessWidget {
  const AppLoaderOverlay({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AppLoader.instance,
      builder: (context, _) {
        final visible = AppLoader.instance.visible;
        return AnimatedSwitcher(
          duration: const Duration(milliseconds: 240),
          switchInCurve: Curves.easeOut,
          switchOutCurve: Curves.easeIn,
          child: visible
              ? const _LoaderScrim(key: ValueKey('loader_on'))
              : const SizedBox.shrink(key: ValueKey('loader_off')),
        );
      },
    );
  }
}

class _LoaderScrim extends StatelessWidget {
  const _LoaderScrim({super.key});

  @override
  Widget build(BuildContext context) {
    final shortest = MediaQuery.sizeOf(context).shortestSide;
    final logoHeight = (shortest * 0.5).clamp(140.0, 280.0);

    return SizedBox.expand(
      // Swallow touches so nothing underneath is tapped mid-reload.
      child: AbsorbPointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              radius: 0.95,
              colors: [
                BrandPalette.bgMid.withValues(alpha: 0.96),
                BrandPalette.bgDeep.withValues(alpha: 0.98),
              ],
            ),
          ),
          child: Center(
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(begin: 0.88, end: 1),
              duration: const Duration(milliseconds: 420),
              curve: Curves.easeOutCubic,
              builder: (context, scale, child) =>
                  Transform.scale(scale: scale, child: child),
              child: SupasokaLoader(size: logoHeight),
            ),
          ),
        ),
      ),
    );
  }
}

/// Inline version of the splash logo for in-place loading states (video
/// buffering, empty lists, processing screens…). Owns its own animation.
class SupasokaLoader extends StatefulWidget {
  const SupasokaLoader({super.key, this.size = 96});

  /// Height of the logo in logical pixels.
  final double size;

  @override
  State<SupasokaLoader> createState() => _SupasokaLoaderState();
}

class _SupasokaLoaderState extends State<SupasokaLoader>
    with SingleTickerProviderStateMixin {
  late final AnimationController _spin = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2600),
  )..repeat();

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SupasokaSpinningLogo(spin: _spin, size: widget.size);
  }
}
