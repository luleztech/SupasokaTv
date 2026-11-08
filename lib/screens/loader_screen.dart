import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:supasoka/services/content_store.dart';
import 'package:supasoka/services/network_reachability.dart';
import 'package:supasoka/services/subscription_store.dart';
import 'package:supasoka/services/user_identity.dart';
import 'package:supasoka/theme/brand_palette.dart';
import 'package:supasoka/widgets/internet_required_card.dart';
import 'package:supasoka/widgets/supasoka_spinning_logo.dart';

const _bgDeep = BrandPalette.bgDeep;
const _bgMid = BrandPalette.bgMid;

/// Cold-start splash: the Supasoka "S" with its football spinning in 3D as the
/// loading indicator. Exit is synced with [ContentStore.bootstrapForSplash].
class LoaderScreen extends StatefulWidget {
  const LoaderScreen({super.key, required this.onDone});

  final VoidCallback onDone;

  @override
  State<LoaderScreen> createState() => _LoaderScreenState();
}

class _LoaderScreenState extends State<LoaderScreen> with TickerProviderStateMixin {
  late final AnimationController _spinCtrl;
  late final AnimationController _introCtrl;
  late final AnimationController _exitCtrl;

  late final Animation<double> _introScale;
  late final Animation<double> _introOpacity;
  late final Animation<double> _exitFade;

  bool _bootStarted = false;
  bool _navigating = false;

  @override
  void initState() {
    super.initState();

    // One full turn of the ball per cycle; linear so it reads as "loading".
    _spinCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2600),
    )..repeat();

    _introCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 700),
    );
    _introScale = Tween<double>(begin: 0.86, end: 1).animate(
      CurvedAnimation(parent: _introCtrl, curve: Curves.easeOutCubic),
    );
    _introOpacity = CurvedAnimation(
      parent: _introCtrl,
      curve: const Interval(0.0, 0.7, curve: Curves.easeOut),
    );

    _exitCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 260),
    );
    _exitFade = CurvedAnimation(parent: _exitCtrl, curve: Curves.easeIn);

    // Start the intro immediately so the mark shows on the very first frame.
    unawaited(_introCtrl.forward());
    WidgetsBinding.instance.addPostFrameCallback((_) => _runBoot());
  }

  Future<void> _runBoot() async {
    if (_bootStarted) return;
    _bootStarted = true;
    if (!mounted) return;

    if (!await _hasInternetConnection()) {
      if (!mounted) return;
      await _promptUntilOnline();
      if (!mounted) return;
    }

    if (!mounted) return;
    // Let the ball complete a few visible turns before leaving, even on fast loads.
    final minSplash = Future<void>.delayed(const Duration(milliseconds: 900));
    final load = context.read<ContentStore>().bootstrapForSplash();

    await Future.wait([minSplash, load]);

    if (!mounted) return;

    unawaited(_registerUserIdentityAfterHome());

    await _exitCtrl.forward();
    _goDone();
  }

  Future<void> _registerUserIdentityAfterHome() async {
    try {
      final savedPhone = await UserIdentity.getSavedPhoneNumber();
      final reg = await UserIdentity.registerWithBackend(phone: savedPhone);
      if (reg.premiumUntilMs != null &&
          reg.premiumUntilMs! > DateTime.now().millisecondsSinceEpoch) {
        await SubscriptionStore.setPremiumUntilMs(reg.premiumUntilMs!);
      }
      await SubscriptionStore.syncPremiumFromBackend(force: true);
      await SubscriptionStore.refreshNotifierFromPrefs();
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('Deferred user registration failed: $e\n$st');
      }
    }
  }

  void _goDone() {
    if (_navigating || !mounted) return;
    _navigating = true;
    Future<void>.delayed(const Duration(milliseconds: 80), () {
      if (mounted) widget.onDone();
    });
  }

  Future<void> _promptUntilOnline() async {
    while (mounted) {
      if (await _hasInternetConnection()) return;
      if (!mounted) return;

      await Future<void>.delayed(Duration.zero);
      if (!mounted) return;
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;

      await showDialog<void>(
        context: context,
        useRootNavigator: true,
        barrierDismissible: false,
        barrierColor: _bgDeep.withValues(alpha: 0.94),
        builder: (ctx) => PopScope(
          canPop: false,
          child: Dialog(
            backgroundColor: Colors.transparent,
            elevation: 0,
            shadowColor: Colors.transparent,
            surfaceTintColor: Colors.transparent,
            insetPadding: const EdgeInsets.symmetric(horizontal: 22, vertical: 24),
            child: InternetRequiredCard(
              onRetry: () => Navigator.of(ctx).pop(),
            ),
          ),
        ),
      );
    }
  }

  Future<bool> _hasInternetConnection() async {
    return NetworkReachability.canProceedOnline(
      generalTimeout: Duration(seconds: kIsWeb ? 8 : 5),
      backendTimeout: Duration(seconds: kIsWeb ? 12 : 10),
    );
  }

  @override
  void dispose() {
    _spinCtrl.dispose();
    _introCtrl.dispose();
    _exitCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final logoHeight = (size.shortestSide * 0.56).clamp(150.0, 300.0);

    return Scaffold(
      backgroundColor: _bgDeep,
      body: FadeTransition(
        opacity: Tween<double>(begin: 1.0, end: 0.0).animate(_exitFade),
        child: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: RadialGradient(
              center: Alignment.center,
              radius: 0.9,
              colors: [_bgMid, _bgDeep],
            ),
          ),
          child: Center(
            child: AnimatedBuilder(
              animation: _introCtrl,
              builder: (context, child) => Opacity(
                opacity: _introOpacity.value,
                child: Transform.scale(scale: _introScale.value, child: child),
              ),
              child: SupasokaSpinningLogo(spin: _spinCtrl, size: logoHeight),
            ),
          ),
        ),
      ),
    );
  }
}
