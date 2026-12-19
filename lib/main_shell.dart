import 'dart:async';
import 'package:flutter/material.dart';
import 'package:ionicons/ionicons.dart';
import 'package:provider/provider.dart';
import 'package:supasoka/screens/home_screen.dart';
import 'package:supasoka/screens/payment_screen.dart';
import 'package:supasoka/screens/profile_screen.dart';
import 'package:supasoka/screens/radio_screen.dart';
import 'package:supasoka/screens/ratiba_screen.dart';
import 'package:supasoka/screens/search_screen.dart';
import 'package:supasoka/services/content_store.dart';
import 'package:supasoka/services/push_notification_service.dart';
import 'package:supasoka/services/ratiba_service.dart';
import 'package:supasoka/services/subscription_store.dart';
import 'package:supasoka/theme/app_theme.dart';
import 'package:supasoka/theme/app_typography.dart';
import 'package:supasoka/theme/brand_palette.dart';
import 'package:supasoka/widgets/internet_required_card.dart';
import 'package:supasoka/widgets/radio_mini_player.dart';
import 'package:supasoka/widgets/supasoka_loader.dart';

/// Fast `/config-meta` poll + full fetch only when the server sync cursor changes (admin updates).
class MainShell extends StatefulWidget {
  const MainShell({super.key});

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  Timer? _configPoll;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final cs = context.read<ContentStore>();
      if (cs.ready) {
        unawaited(cs.pollConfigMeta());
        unawaited(SubscriptionStore.syncPremiumFromBackend());
      }
      _consumePendingPushTab();
    });
    PushNotificationService.pendingOpenTab.addListener(_consumePendingPushTab);
    // Config meta is cheap; premium sync is heavier — keep it out of the fast poll.
    _configPoll = Timer.periodic(const Duration(seconds: 3), (_) {
      if (!mounted) return;
      final cs = context.read<ContentStore>();
      if (cs.ready) {
        unawaited(cs.pollConfigMeta());
      }
    });
  }

  void _consumePendingPushTab() {
    if (!mounted) return;
    final target = PushNotificationService.pendingOpenTab.value;
    if (target == 'ratiba') {
      PushNotificationService.pendingOpenTab.value = null;
      context.read<AppNav>().setTab(AppTab.ratiba);
      unawaited(context.read<RatibaStore>().ensureInitialized());
    }
  }

  @override
  void dispose() {
    PushNotificationService.pendingOpenTab.removeListener(_consumePendingPushTab);
    _configPoll?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final nav = context.watch<AppNav>();
    final refreshing = context.watch<ContentStore>().refreshing;
    final bottom = MediaQuery.paddingOf(context).bottom;

    return Stack(
      fit: StackFit.expand,
      children: [
        Scaffold(
          backgroundColor: BrandPalette.bgDeep,
          extendBody: true,
          body: Column(
            children: [
              if (refreshing)
                const LinearProgressIndicator(
                  minHeight: 2,
                  backgroundColor: BrandPalette.bgMid,
                  color: BrandPalette.accent,
                ),
              Expanded(
                child: IndexedStack(
                  index: nav.currentTab,
                  children: const [
                    HomeScreen(key: ValueKey('home_tab')),
                    RatibaScreen(key: ValueKey('ratiba_tab')),
                    RadioScreen(key: ValueKey('radio_tab')),
                    SearchScreen(key: ValueKey('search_tab')),
                    PaymentScreen(
                      key: ValueKey('unlock_tab'),
                      playGuideWhenTabActive: true,
                    ),
                    ProfileScreen(key: ValueKey('profile_tab')),
                  ],
                ),
              ),
            ],
          ),
          bottomNavigationBar: MediaQuery.viewInsetsOf(context).bottom > 0
              ? null
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const RadioMiniPlayer(),
                    _BottomNav(
                      currentTab: nav.currentTab,
                      bottomInset: bottom,
                      onTap: (i) => _onTabTap(context, i),
                    ),
                  ],
                ),
        ),
        if (context.watch<ContentStore>().connectionBlocked)
          Positioned.fill(
            child: Material(
              color: BrandPalette.bgDeep.withValues(alpha: 0.97),
              child: SafeArea(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 22),
                    child: InternetRequiredCard(
                      busy: refreshing,
                      onRetry: () {
                        final cs = context.read<ContentStore>();
                        unawaited(AppLoader.run(cs.refresh));
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  void _onTabTap(BuildContext context, int i) {
    final changed = context.read<AppNav>().setTab(i);
    if (!changed) return;
    // Ratiba & Radio tabs are 100% free and open immediately without splash blocking.
    if (i == AppTab.ratiba) {
      unawaited(context.read<RatibaStore>().ensureInitialized());
      return;
    }
    if (i == AppTab.radio) return;
    final store = context.read<ContentStore>();
    // Every tab opens with the splash loader while content (and, for the
    // account/unlock tabs, premium status) is really re-fetched.
    unawaited(
      AppLoader.run(() async {
        await store.refresh();
        if (i == AppTab.unlock || i == AppTab.profile) {
          await SubscriptionStore.syncPremiumFromBackend();
        }
      }),
    );
  }
}

class _NavDef {
  const _NavDef(this.tab, this.label, this.icon, this.activeIcon);
  final int tab;
  final String label;
  final IconData icon;
  final IconData activeIcon;
}

const _navItems = <_NavDef>[
  _NavDef(AppTab.home, 'Nyumbani', Ionicons.home_outline, Ionicons.home),
  _NavDef(AppTab.ratiba, 'Ratiba', Ionicons.football_outline, Ionicons.football),
  _NavDef(AppTab.radio, 'Redio', Ionicons.radio_outline, Ionicons.radio),
  _NavDef(AppTab.search, 'Tafuta', Ionicons.search_outline, Ionicons.search),
  _NavDef(AppTab.unlock, 'Fungua', Ionicons.key_outline, Ionicons.key),
  _NavDef(AppTab.profile, 'Akaunti', Ionicons.person_outline, Ionicons.person),
];

/// Flat, solid bottom bar: edge to edge, no rounding, no gradient. It runs down
/// to the very bottom of the screen (behind the system gesture area); the
/// selected tab gets an accent line on top and an accent icon + label.
class _BottomNav extends StatelessWidget {
  const _BottomNav({
    required this.currentTab,
    required this.bottomInset,
    required this.onTap,
  });

  final int currentTab;
  final double bottomInset;
  final ValueChanged<int> onTap;

  static const double _height = 60;
  static const Color _background = Color(0xFF0C1424);

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      height: _height + bottomInset,
      padding: EdgeInsets.only(bottom: bottomInset),
      decoration: BoxDecoration(
        color: _background,
        border: Border(
          top: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
        ),
      ),
      child: Row(
        children: [
          for (final item in _navItems)
            Expanded(
              child: _NavButton(
                item: item,
                selected: item.tab == currentTab,
                onTap: () => onTap(item.tab),
              ),
            ),
        ],
      ),
    );
  }
}

class _NavButton extends StatelessWidget {
  const _NavButton({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  final _NavDef item;
  final bool selected;
  final VoidCallback onTap;

  static const _muted = Color(0xFF7C8AA0);
  static const _active = BrandPalette.orangeRed;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: item.label,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          splashColor: Colors.white.withValues(alpha: 0.06),
          highlightColor: Colors.transparent,
          child: Stack(
            children: [
              if (selected)
                const Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: SizedBox(height: 3, child: ColoredBox(color: _active)),
                ),
              Positioned.fill(child: _content()),
            ],
          ),
        ),
      ),
    );
  }

  Widget _content() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedScale(
            scale: selected ? 1.12 : 1,
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOutBack,
            child: Icon(
              selected ? item.activeIcon : item.icon,
              size: 22,
              color: selected ? _active : _muted,
            ),
          ),
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: AnimatedDefaultTextStyle(
                duration: const Duration(milliseconds: 220),
                style:
                    inter(
                      10,
                      weight: selected ? FontWeight.w800 : FontWeight.w600,
                    ).copyWith(
                      color: selected ? _active : _muted,
                      height: 1,
                      letterSpacing: 0.1,
                    ),
                child: Text(item.label, maxLines: 1),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
