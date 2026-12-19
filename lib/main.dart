import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:provider/provider.dart';
import 'package:supasoka/main_shell.dart';
import 'package:supasoka/screens/force_update_screen.dart';
import 'package:supasoka/screens/loader_screen.dart';
import 'package:supasoka/screens/capture_guard_screen.dart';
import 'package:supasoka/services/content_store.dart';
import 'package:supasoka/services/ipv4_http.dart';
import 'package:supasoka/services/push_notification_service.dart';
import 'package:supasoka/services/radio_catalog_service.dart';
import 'package:supasoka/services/radio_player_controller.dart';
import 'package:supasoka/services/ratiba_service.dart';
import 'package:supasoka/services/user_identity.dart';
import 'package:supasoka/services/premium_recovery.dart';
import 'package:supasoka/services/promotional_offer_service.dart';
import 'package:supasoka/services/subscription_store.dart';
import 'package:supasoka/theme/app_theme.dart';
import 'package:supasoka/theme/brand_palette.dart';
import 'package:supasoka/widgets/promotional_offer_dialog.dart';
import 'package:supasoka/widgets/supasoka_loader.dart';

/// Hides the Material scrollbar thumb (Common on web/desktop; keeps scrolling unchanged).
class _NoScrollbarScrollBehavior extends MaterialScrollBehavior {
  const _NoScrollbarScrollBehavior();

  @override
  Widget buildScrollbar(BuildContext context, Widget child, ScrollableDetails details) {
    return child;
  }
}

Future<void> main() async {
  installIpv4FirstHttp();
  WidgetsFlutterBinding.ensureInitialized();
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    final captureApps = await _findCaptureApps();
    if (captureApps.isNotEmpty) {
      runApp(CaptureGuardScreen(
        initialApps: captureApps,
        onAllowed: _startSupasoka,
      ));
      return;
    }
  }
  await _startSupasoka();
}

Future<List<Map<String, String>>> _findCaptureApps() async {
  try {
    const channel = MethodChannel('com.ayubu.supasoka/security_guard');
    final result = await channel.invokeMethod<List<dynamic>>('findCaptureApps');
    return (result ?? const <dynamic>[])
        .whereType<Map>()
        .map((app) => <String, String>{
              'packageName': app['packageName']?.toString() ?? '',
              'label': app['label']?.toString() ?? 'Unknown app',
            })
        .where((app) => app['packageName']!.isNotEmpty)
        .toList(growable: false);
  } on MissingPluginException {
    return const [];
  } on PlatformException {
    return const [];
  }
}

Future<void> _startSupasoka() async {
  if (!kIsWeb) {
    MediaKit.ensureInitialized();
  }
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.light,
    statusBarBrightness: Brightness.dark,
  ));
  // Keep only fast local reads before first frame — Firebase + network sync runs after [runApp].
  await UserIdentity.resetIdentityIfFreshInstall();
  final themeController = await ThemeController.load();
  await SubscriptionStore.refreshNotifierFromPrefs();
  final contentStore = ContentStore();
  runApp(SupasokaApp(themeController: themeController, contentStore: contentStore));
  unawaited(_initializeDeferredServices());
}

/// Push, premium sync, and topics — must not block cold start / splash first paint.
Future<void> _initializeDeferredServices() async {
  try {
    await PushNotificationService.initialize();
  } catch (e, st) {
    if (kDebugMode) {
      debugPrint('Deferred FCM init failed: $e\n$st');
    }
  }
  try {
    await PremiumRecovery.recoverPendingPaymentIfAny();
    final savedPhone = await UserIdentity.getSavedPhoneNumber();
    final reg = await UserIdentity.registerWithBackend(phone: savedPhone);
    if (reg.premiumUntilMs != null &&
        reg.premiumUntilMs! > DateTime.now().millisecondsSinceEpoch) {
      await SubscriptionStore.setPremiumUntilMs(reg.premiumUntilMs!);
    }
    await SubscriptionStore.syncPremiumFromBackend(force: true);
    final isPremium =
        SubscriptionStore.premiumUntilNotifier.value?.isAfter(DateTime.now()) ?? false;
    await PushNotificationService.syncAudienceTopics(isPremium: isPremium);
    final publicId = reg.publicId.isNotEmpty
        ? reg.publicId
        : await UserIdentity.getOrCreatePublicId();
    await PushNotificationService.syncDirectUserTopic(publicId);
  } catch (e, st) {
    if (kDebugMode) {
      debugPrint('Deferred subscription/topics sync failed: $e\n$st');
    }
  }
}

class SupasokaApp extends StatelessWidget {
  const SupasokaApp({super.key, required this.themeController, required this.contentStore});

  final ThemeController themeController;
  final ContentStore contentStore;

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: themeController),
        ChangeNotifierProvider.value(value: contentStore),
        ChangeNotifierProvider(create: (_) => AppNav()),
        ChangeNotifierProvider(create: (_) => RatibaStore()),
        ChangeNotifierProvider(
          create: (_) => RadioCatalogStore()..ensureLoaded(),
        ),
        ChangeNotifierProxyProvider<RadioCatalogStore, RadioPlayerController>(
          create: (_) => RadioPlayerController(),
          update: (_, catalog, player) =>
              (player ?? RadioPlayerController())..attachCatalog(catalog),
        ),
      ],
      child: Consumer<ThemeController>(
        builder: (context, tc, _) {
          final bg = BrandPalette.bgDeep;
          final baseTheme = ThemeData(
            useMaterial3: true,
            brightness: Brightness.dark,
            scaffoldBackgroundColor: bg,
            colorScheme: ColorScheme.dark(primary: BrandPalette.accent, surface: bg),
          );
          return MaterialApp(
            title: 'Supasoka',
            debugShowCheckedModeBanner: false,
            scrollBehavior: const _NoScrollbarScrollBehavior(),
            theme: baseTheme.copyWith(
              textTheme: baseTheme.textTheme.apply(
                decoration: TextDecoration.none,
                decorationColor: Colors.transparent,
              ),
              primaryTextTheme: baseTheme.primaryTextTheme.apply(
                decoration: TextDecoration.none,
                decorationColor: Colors.transparent,
              ),
            ),
            builder: (context, child) {
              return DefaultTextStyle.merge(
                style: const TextStyle(
                  decoration: TextDecoration.none,
                  decorationColor: Colors.transparent,
                  decorationThickness: 0,
                ),
                // Splash-style loader above every screen / pushed route.
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    child ?? const SizedBox.shrink(),
                    const Positioned.fill(child: AppLoaderOverlay()),
                  ],
                ),
              );
            },
            home: const _RootNavigator(),
          );
        },
      ),
    );
  }
}

class _RootNavigator extends StatefulWidget {
  const _RootNavigator();

  @override
  State<_RootNavigator> createState() => _RootNavigatorState();
}

class _RootNavigatorState extends State<_RootNavigator> with WidgetsBindingObserver {
  bool _loaded = false;
  bool _notifPromptChecked = false;
  bool _initialOfferChecked = false;
  bool _offerDialogOpen = false;
  Timer? _premiumSyncTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Cooldown inside syncPremiumFromBackend (force: false) — avoid edge 429s.
    _premiumSyncTimer = Timer.periodic(const Duration(seconds: 45), (_) {
      if (!mounted || !_loaded) return;
      unawaited(_syncPremiumAndTopics());
    });
  }

  @override
  void dispose() {
    _premiumSyncTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  DateTime? _backgroundedAt;

  /// Coming back after at least this long re-opens the app with the splash loader.
  static const _resumeReloadAfter = Duration(seconds: 20);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _backgroundedAt = DateTime.now();
    }
    if (state == AppLifecycleState.resumed && _loaded && mounted) {
      final since = _backgroundedAt;
      _backgroundedAt = null;
      final showLoader =
          since != null && DateTime.now().difference(since) >= _resumeReloadAfter;
      unawaited(_handleAppResume(showLoader: showLoader));
    }
  }

  Future<void> _handleAppResume({bool showLoader = false}) async {
    final captureApps = await _findCaptureApps();
    if (!mounted) return;
    if (captureApps.isNotEmpty) {
      final themeController = context.read<ThemeController>();
      final contentStore = context.read<ContentStore>();
      runApp(CaptureGuardScreen(
        initialApps: captureApps,
        onAllowed: () async => runApp(SupasokaApp(
          themeController: themeController,
          contentStore: contentStore,
        )),
      ));
      return;
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final store = context.read<ContentStore>();
      Future<void> reload() async {
        await store.checkUpdateFromServer();
        if (!mounted) return;
        await store.refresh();
      }

      unawaited(showLoader ? AppLoader.run(reload) : reload());
      unawaited(
        UserIdentity.registerWithBackend().then((_) async {
          if (!PushNotificationService.isReady) return;
          final pid = await UserIdentity.getOrCreatePublicId();
          return PushNotificationService.syncDirectUserTopic(pid);
        }),
      );
      unawaited(_syncPremiumAndTopics(force: true));
      unawaited(
        _maybeShowPromotionalOffer(delay: const Duration(milliseconds: 700)),
      );
    });
  }

  Future<void> _maybeShowPromotionalOffer({
    Duration delay = Duration.zero,
  }) async {
    if (delay > Duration.zero) {
      await Future<void>.delayed(delay);
    }
    if (!mounted || !_loaded || _offerDialogOpen) return;
    if (context.read<ContentStore>().updateRequired) return;
    if (SubscriptionStore.isPremiumActiveLocal()) return;

    final snap = await PromotionalOfferService.fetchActiveOffer();
    if (!mounted || !_loaded || _offerDialogOpen) return;
    if (context.read<ContentStore>().updateRequired) return;
    if (SubscriptionStore.isPremiumActiveLocal()) return;
    if (snap == null || !snap.eligible || snap.offer == null) return;

    _offerDialogOpen = true;
    try {
      await showPromotionalOfferPopup(context, initialSnapshot: snap);
    } finally {
      _offerDialogOpen = false;
    }
  }

  Future<void> _syncPremiumAndTopics({bool force = false}) async {
    await SubscriptionStore.syncPremiumFromBackend(force: force);
    if (!PushNotificationService.isReady) return;
    final isPremium = SubscriptionStore.isPremiumActiveLocal();
    await PushNotificationService.syncAudienceTopics(isPremium: isPremium);
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) {
      return LoaderScreen(
        onDone: () => setState(() => _loaded = true),
      );
    }

    final store = context.watch<ContentStore>();
    if (store.updateRequired) {
      final update = store.appUpdateStatus;
      return ForceUpdateScreen(
        currentVersion: update.currentVersion,
        currentBuild: update.currentBuild,
        minVersion: update.minVersion,
        latestVersion: update.latestVersion,
        minBuild: update.minBuild,
        latestBuild: update.latestBuild,
        playStoreUrl: update.playStoreUrl,
        onRecheck: () => store.checkUpdateFromServer(),
      );
    }

    if (!_notifPromptChecked) {
      _notifPromptChecked = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _maybeAskNotificationPermission());
    }
    if (!_initialOfferChecked) {
      _initialOfferChecked = true;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => unawaited(
          _maybeShowPromotionalOffer(delay: const Duration(milliseconds: 550)),
        ),
      );
    }
    return const MainShell();
  }

  Future<void> _maybeAskNotificationPermission() async {
    if (!mounted || !PushNotificationService.isSupported) return;
    final shouldAsk = await PushNotificationService.shouldShowPermissionPrompt();
    if (!mounted || !shouldAsk) return;

    final granted = await PushNotificationService.requestPermissionFromPrompt();
    if (!mounted || !granted) return;
    final isPremium =
        SubscriptionStore.premiumUntilNotifier.value?.isAfter(DateTime.now()) ?? false;
    await PushNotificationService.syncAudienceTopics(isPremium: isPremium);
  }
}
