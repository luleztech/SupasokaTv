import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:ionicons/ionicons.dart';
import 'package:provider/provider.dart';
import 'package:supasoka/screens/home_screen.dart';
import 'package:supasoka/screens/payment_screen.dart';
import 'package:supasoka/screens/profile_screen.dart';
import 'package:supasoka/screens/search_screen.dart';
import 'package:supasoka/services/content_store.dart';
import 'package:supasoka/services/subscription_store.dart';
import 'package:supasoka/theme/app_theme.dart';
import 'package:supasoka/theme/app_typography.dart';
import 'package:supasoka/theme/brand_palette.dart';
import 'package:supasoka/widgets/internet_required_card.dart';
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
    });
    // Config meta is cheap; premium sync is heavier — keep it out of the fast poll.
    _configPoll = Timer.periodic(const Duration(seconds: 3), (_) {
      if (!mounted) return;
      final cs = context.read<ContentStore>();
      if (cs.ready) {
        unawaited(cs.pollConfigMeta());
      }
    });
  }

  @override
  void dispose() {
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
              : _BottomNav(
                  currentTab: nav.currentTab,
                  bottomInset: bottom,
                  onTap: (i) => _onTabTap(context, i),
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
  _NavDef(AppTab.search, 'Tafuta', Ionicons.search_outline, Ionicons.search),
  _NavDef(AppTab.unlock, 'Fungua', Ionicons.key_outline, Ionicons.key),
  _NavDef(AppTab.profile, 'Akaunti', Ionicons.person_outline, Ionicons.person),
];

/// Floating glass bar: four equal tabs with an orange pill that slides to the
/// selected one. The selected tab lifts its icon and shows its label.
class _BottomNav extends StatelessWidget {
  const _BottomNav({
    required this.currentTab,
    required this.bottomInset,
    required this.onTap,
  });

  final int currentTab;
  final double bottomInset;
  final ValueChanged<int> onTap;

  static const double _height = 66;
  static const double _pad = 6;

  @override
  Widget build(BuildContext context) {
    var index = _navItems.indexWhere((e) => e.tab == currentTab);
    if (index < 0) index = 0;
    final count = _navItems.length;

    return Padding(
      padding: EdgeInsets.fromLTRB(18, 0, 18, bottomInset + 2),
      child: SizedBox(
        height: _height,
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(26),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.55),
                blurRadius: 30,
                offset: const Offset(0, 12),
              ),
              BoxShadow(
                color: BrandPalette.orangeRed.withValues(alpha: 0.10),
                blurRadius: 24,
                spreadRadius: -4,
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(26),
            child: BackdropFilter(
              filter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: const Color(0xFF0C1424).withValues(alpha: 0.88),
                  borderRadius: BorderRadius.circular(26),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.09),
                  ),
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.white.withValues(alpha: 0.06),
                      Colors.white.withValues(alpha: 0.0),
                    ],
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(_pad),
                  child: LayoutBuilder(
                    builder: (context, c) {
                      final slotW = c.maxWidth / count;
                      return Stack(
                        children: [
                          AnimatedPositioned(
                            duration: const Duration(milliseconds: 340),
                            curve: Curves.easeOutBack,
                            left: slotW * index,
                            top: 0,
                            bottom: 0,
                            width: slotW,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(21),
                                gradient: BrandPalette.orangeGradient,
                                boxShadow: [
                                  BoxShadow(
                                    color: BrandPalette.orangeRed.withValues(
                                      alpha: 0.45,
                                    ),
                                    blurRadius: 16,
                                    offset: const Offset(0, 5),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          Row(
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
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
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
          borderRadius: BorderRadius.circular(21),
          splashColor: Colors.white.withValues(alpha: 0.08),
          highlightColor: Colors.transparent,
          child: Center(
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
                    color: selected ? Colors.white : _muted,
                  ),
                ),
                const SizedBox(height: 4),
                AnimatedDefaultTextStyle(
                  duration: const Duration(milliseconds: 220),
                  style:
                      inter(
                        10.5,
                        weight: selected ? FontWeight.w800 : FontWeight.w600,
                      ).copyWith(
                        color: selected ? Colors.white : _muted,
                        height: 1,
                        letterSpacing: 0.2,
                      ),
                  child: Text(item.label, maxLines: 1),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
