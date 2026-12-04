import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ionicons/ionicons.dart';
import 'package:provider/provider.dart';
import 'package:supasoka/data/app_data.dart';
import 'package:supasoka/screens/payment_screen.dart';
import 'package:supasoka/screens/player/player_screen.dart';
import 'package:supasoka/services/content_store.dart';
import 'package:supasoka/services/subscription_store.dart';
import 'package:supasoka/theme/app_theme.dart';
import 'package:supasoka/theme/app_typography.dart';
import 'package:supasoka/theme/brand_palette.dart';
import 'package:supasoka/widgets/unlock_all_promo.dart';
import 'package:supasoka/widgets/channel_card.dart';
import 'package:supasoka/widgets/pro_shimmer.dart';
import 'package:supasoka/widgets/safe_network_image.dart';
import 'package:supasoka/widgets/supasoka_loader.dart';
import 'package:supasoka/widgets/whatsapp_fab.dart';

const List<String> _kHomeCategoryOrder = [
  'mpira',
  'football',
  'sports',
  'tamthilia',
  'movies',
  'habari',
  'news',
];

const List<({String title, List<String> keys})> _kHomeCategorySections = [
  (title: 'Mpira', keys: ['mpira', 'football', 'sports']),
  (title: 'tamthilia', keys: ['tamthilia', 'movies']),
  (title: 'habari', keys: ['habari', 'news']),
];

/// Fixed channel card size on home rails (poster area).
const double _kHomeRailTileWidth = 180;
const double _kHomeRailPosterHeight = 220;
const double _kHomeRailTileHeight = _kHomeRailPosterHeight + 44;
const double _kHomeSectionGap = 8;
const double _kHomeSectionHeaderGap = 6;

String _homeCategoryTitle(String cat) {
  switch (cat) {
    case 'football':
    case 'mpira':
    case 'sports':
      return 'Mpira';
    case 'movies':
    case 'tamthilia':
      return 'tamthilia';
    case 'news':
    case 'habari':
      return 'habari';
    default:
      return categoryPillLabel(cat);
  }
}

int _homeCategoryRankKey(String key) {
  final rank = _kHomeCategoryOrder.indexOf(key);
  return rank == -1 ? 1000 : rank;
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _carousel = PageController();
  int _carouselIndex = 0;
  Timer? _carouselTimer;

  static const _carouselAutoInterval = Duration(seconds: 4);
  static const _carouselAnimDuration = Duration(milliseconds: 700);

  void _restartCarouselAutoPlay() {
    _carouselTimer?.cancel();
    _carouselTimer = Timer.periodic(
      _carouselAutoInterval,
      (_) => _advanceCarousel(),
    );
  }

  void _advanceCarousel() {
    if (!mounted) return;
    final slides = context.read<ContentStore>().carouselSlides;
    if (slides.length < 2 || !_carousel.hasClients) return;
    final current = _carousel.page?.round() ?? _carouselIndex;
    final next = (current + 1) % slides.length;
    _carousel.animateToPage(
      next,
      duration: _carouselAnimDuration,
      curve: Curves.easeInOutCubic,
    );
  }

  void _onCarouselPageChanged(int index) {
    setState(() => _carouselIndex = index);
    _restartCarouselAutoPlay();
  }

  @override
  void initState() {
    super.initState();
    _restartCarouselAutoPlay();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final store = context.read<ContentStore>();
      if (store.ready && store.channels.isEmpty && !store.refreshing) {
        unawaited(store.refresh());
      }
    });
  }

  @override
  void dispose() {
    _carouselTimer?.cancel();
    _carousel.dispose();
    super.dispose();
  }

  void _openChannel(BuildContext context, int channelId) {
    final ch = context.read<ContentStore>().channelById(channelId);
    final isPremium =
        SubscriptionStore.premiumUntilNotifier.value?.isAfter(DateTime.now()) ??
        false;
    if (ch != null && !ch.free && !isPremium) {
      Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => const PaymentScreen()));
    } else {
      openChannelPlayback(context, channelId);
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ContentStore>();
    final channels = store.channels;
    final carouselSlides = store.carouselSlides;
    final filtered = channels;

    return ValueListenableBuilder<DateTime?>(
      valueListenable: SubscriptionStore.premiumUntilNotifier,
      builder: (context, value, child) {
        final isPremium =
            SubscriptionStore.premiumUntilNotifier.value?.isAfter(
              DateTime.now(),
            ) ??
            false;

        final browseSlivers = <Widget>[];

        if ((!store.ready || store.refreshing) && channels.isEmpty) {
          browseSlivers.add(
            const SliverToBoxAdapter(child: _HomeLoadingSection()),
          );
        } else if (filtered.isEmpty) {
          browseSlivers.add(
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 48, 16, 32),
                child: Column(
                  children: [
                    Icon(
                      Ionicons.tv_outline,
                      size: 44,
                      color: BrandPalette.white.withValues(alpha: 0.25),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      channels.isEmpty
                          ? 'Hakuna channel bado'
                          : 'Hakuna channel',
                      textAlign: TextAlign.center,
                      style: rajdhani(15, weight: FontWeight.w700).copyWith(
                        color: BrandPalette.white.withValues(alpha: 0.65),
                      ),
                    ),
                    if (channels.isEmpty) ...[
                      const SizedBox(height: 8),
                      Text(
                        'Vuta chini ili kupakia tena',
                        textAlign: TextAlign.center,
                        style: rajdhani(12, weight: FontWeight.w500).copyWith(
                          color: BrandPalette.white.withValues(alpha: 0.4),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        } else {
          final freeChannels = channels.where((ch) => ch.free).toList();
          if (freeChannels.isNotEmpty) {
            browseSlivers.add(
              SliverToBoxAdapter(
                child: _ChannelRailSection(
                  title: 'Chaneli za bure',
                  sectionStyle: HomeSectionStyle.forTitle('bure'),
                  channels: freeChannels,
                  lockedFor: (_) => false,
                  onChannel: (ch) => _openChannel(context, ch.id),
                ),
              ),
            );
          }
          if (!isPremium) {
            browseSlivers.add(
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: UnlockAllPromoCard(
                    onPressed: () =>
                        context.read<AppNav>().setTab(AppTab.unlock),
                  ),
                ),
              ),
            );
          }
          final newest = channels.reversed.take(12).toList();
          if (newest.isNotEmpty) {
            browseSlivers.add(
              SliverToBoxAdapter(
                child: _ChannelRailSection(
                  title: 'Mpya Zilizoongezwa',
                  sectionStyle: HomeSectionStyle.forTitle('mpya'),
                  channels: newest,
                  lockedFor: (ch) => !ch.free && !isPremium,
                  onChannel: (ch) => _openChannel(context, ch.id),
                ),
              ),
            );
          }
          final renderedKeys = <String>{};
          for (final section in _kHomeCategorySections) {
            final keySet = section.keys.toSet();
            final list = channels
                .where((ch) => keySet.contains(ch.cat))
                .toList();
            if (list.isEmpty) continue;
            renderedKeys.addAll(section.keys);
            browseSlivers.add(
              SliverToBoxAdapter(
                child: _ChannelRailSection(
                  title: section.title,
                  sectionStyle: HomeSectionStyle.forTitle(section.title),
                  channels: list,
                  lockedFor: (ch) => !ch.free && !isPremium,
                  onChannel: (ch) => _openChannel(context, ch.id),
                ),
              ),
            );
          }
          final remainingKeys =
              channels
                  .map((ch) => ch.cat)
                  .toSet()
                  .where((key) => !renderedKeys.contains(key))
                  .toList()
                ..sort((a, b) {
                  final byRank = _homeCategoryRankKey(
                    a,
                  ).compareTo(_homeCategoryRankKey(b));
                  if (byRank != 0) return byRank;
                  return categoryPillLabel(a).compareTo(categoryPillLabel(b));
                });
          for (final key in remainingKeys) {
            final list = channels.where((ch) => ch.cat == key).toList();
            if (list.isEmpty) continue;
            browseSlivers.add(
              SliverToBoxAdapter(
                child: _ChannelRailSection(
                  title: _homeCategoryTitle(key),
                  sectionStyle: HomeSectionStyle.forCategoryKey(key),
                  channels: list,
                  lockedFor: (ch) => !ch.free && !isPremium,
                  onChannel: (ch) => _openChannel(context, ch.id),
                ),
              ),
            );
          }
        }

        return ColoredBox(
          color: BrandPalette.bgDeep,
          child: Stack(
            fit: StackFit.expand,
            children: [
              const _HomeAmbientBackground(),
              // Pull-to-refresh reloads with the splash loader (no default spinner).
              RefreshIndicator.noSpinner(
                onRefresh: () =>
                    AppLoader.run(context.read<ContentStore>().refresh),
                child: CustomScrollView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: [
                    if (store.loadError != null && !store.connectionBlocked)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                          child: _HomeErrorBanner(
                            message: store.loadError!,
                            onRetry: () =>
                                unawaited(AppLoader.run(store.refresh)),
                          ),
                        ),
                      ),
                    if (carouselSlides.isNotEmpty)
                      // Edge to edge, starting at the very top of the screen. The status bar
                      // stays visible on top of the image.
                      SliverToBoxAdapter(
                        child: _HomeHeroCarousel(
                          controller: _carousel,
                          slides: carouselSlides,
                          activeIndex: _carouselIndex,
                          onPageChanged: _onCarouselPageChanged,
                          onDotTap: (i) {
                            _onCarouselPageChanged(i);
                            _carousel.animateToPage(
                              i,
                              duration: const Duration(milliseconds: 320),
                              curve: Curves.easeOutCubic,
                            );
                          },
                        ),
                      )
                    else
                      // No banner: keep content clear of the status bar.
                      SliverToBoxAdapter(
                        child: SizedBox(
                          height: MediaQuery.paddingOf(context).top + 8,
                        ),
                      ),
                    ...browseSlivers,
                    const SliverToBoxAdapter(child: SizedBox(height: 108)),
                  ],
                ),
              ),
              const WhatsAppFab(),
            ],
          ),
        );
      },
    );
  }
}

// ─── Home visual system (brand palette) ──────────────────────────────────

class _HomeAmbientBackground extends StatelessWidget {
  const _HomeAmbientBackground();

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            BrandPalette.bgDeep,
            BrandPalette.bgMid,
            BrandPalette.bgDeep,
          ],
          stops: [0.0, 0.45, 1.0],
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned(
            top: -60,
            right: -40,
            child: _GlowOrb(
              size: 220,
              color: BrandPalette.accent.withValues(alpha: 0.14),
            ),
          ),
          Positioned(
            top: 180,
            left: -80,
            child: _GlowOrb(
              size: 180,
              color: BrandPalette.accentWarm.withValues(alpha: 0.1),
            ),
          ),
          Positioned(
            bottom: 120,
            right: -30,
            child: _GlowOrb(
              size: 160,
              color: BrandPalette.accent.withValues(alpha: 0.08),
            ),
          ),
        ],
      ),
    );
  }
}

class _HomeLoadingSection extends StatelessWidget {
  const _HomeLoadingSection();

  @override
  Widget build(BuildContext context) {
    const tileW = _kHomeRailTileWidth;
    const posterH = _kHomeRailPosterHeight;
    const tileH = _kHomeRailTileHeight;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 24, 16, 12),
          child: ProShimmer(
            child: Container(
              height: 14,
              width: 148,
              decoration: BoxDecoration(
                color: BrandPalette.bgMid,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
          ),
        ),
        SizedBox(
          height: tileH,
          child: ListView.separated(
            clipBehavior: Clip.none,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            scrollDirection: Axis.horizontal,
            itemCount: 6,
            separatorBuilder: (_, _) => const SizedBox(width: 12),
            itemBuilder: (context, i) => ChannelCardSkeleton(
              width: tileW,
              posterHeight: posterH,
              seed: i + 1,
            ),
          ),
        ),
        const SizedBox(height: 18),
        const Center(child: SupasokaLoader(size: 96)),
        const SizedBox(height: 8),
        Center(
          child: Text(
            'Inapakia channeli…',
            style: rajdhani(
              13,
              weight: FontWeight.w700,
            ).copyWith(color: BrandPalette.white.withValues(alpha: 0.65)),
          ),
        ),
        const SizedBox(height: 28),
      ],
    );
  }
}

class _GlowOrb extends StatelessWidget {
  const _GlowOrb({required this.size, required this.color});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(colors: [color, Colors.transparent]),
      ),
    );
  }
}

class _HomeHeroCarousel extends StatelessWidget {
  const _HomeHeroCarousel({
    required this.controller,
    required this.slides,
    required this.activeIndex,
    required this.onPageChanged,
    required this.onDotTap,
  });

  final PageController controller;
  final List<CarouselSlide> slides;
  final int activeIndex;
  final ValueChanged<int> onPageChanged;
  final ValueChanged<int> onDotTap;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final top = MediaQuery.paddingOf(context).top;
    // The banner runs under the status bar, so it gets the inset on top of its normal height.
    final height = (width * 9 / 16 + 200).clamp(440.0, 500.0) + top;

    return Column(
      children: [
        SizedBox(
          height: height,
          width: double.infinity,
          child: Stack(
            fit: StackFit.expand,
            children: [
              PageView.builder(
                controller: controller,
                itemCount: slides.length,
                onPageChanged: onPageChanged,
                physics: const BouncingScrollPhysics(),
                itemBuilder: (context, i) => _CarouselSlide(
                  item: slides[i],
                  isActive: i == activeIndex,
                  topInset: top,
                ),
              ),
              // Soft scrim so the clock and battery icons stay readable on bright banners.
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                height: top + 36,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.black.withValues(alpha: 0.55),
                          Colors.transparent,
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: List.generate(slides.length, (i) {
            final active = i == activeIndex;
            return GestureDetector(
              onTap: () => onDotTap(i),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 260),
                margin: const EdgeInsets.symmetric(horizontal: 3),
                height: 6,
                width: active ? 22 : 6,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(99),
                  gradient: active ? BrandPalette.activeGradient : null,
                  color: active
                      ? null
                      : BrandPalette.white.withValues(alpha: 0.2),
                ),
              ),
            );
          }),
        ),
        const SizedBox(height: 4),
      ],
    );
  }
}

class _HomeErrorBanner extends StatelessWidget {
  const _HomeErrorBanner({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        color: BrandPalette.bgMid.withValues(alpha: 0.95),
        border: Border.all(color: BrandPalette.accent.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.wifi_tethering_error_rounded,
            color: BrandPalette.accent,
            size: 22,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: rajdhani(
                12,
                weight: FontWeight.w600,
              ).copyWith(color: BrandPalette.white.withValues(alpha: 0.75)),
            ),
          ),
          TextButton(
            onPressed: onRetry,
            child: const Text(
              'Jaribu',
              style: TextStyle(color: BrandPalette.accent),
            ),
          ),
        ],
      ),
    );
  }
}

class _CarouselSlide extends StatelessWidget {
  const _CarouselSlide({
    required this.item,
    this.isActive = true,
    this.topInset = 0,
  });

  final CarouselSlide item;
  final bool isActive;
  final double topInset;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned.fill(
          child: SafeNetworkImage(
            imageUrl: item.img,
            fit: BoxFit.cover,
            alignment: Alignment.center,
            placeholderColor: BrandPalette.bgDeep,
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: 130,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.transparent,
                  BrandPalette.bgDeep.withValues(alpha: 0.82),
                ],
              ),
            ),
          ),
        ),
        Positioned(
          top: topInset + 14,
          left: 14,
          child: _BrandLiveBadge(
            label: item.badge.isNotEmpty ? item.badge : '🔥 Zinazovuma sasa',
          ),
        ),
        Positioned(
          left: 18,
          right: 18,
          bottom: 18,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                item.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: inter(
                  20,
                  weight: FontWeight.w800,
                ).copyWith(color: BrandPalette.white, height: 1.1),
              ),
              const SizedBox(height: 6),
              Text(
                'LIVE • Supasoka',
                style: rajdhani(
                  11,
                  weight: FontWeight.w600,
                ).copyWith(color: BrandPalette.white.withValues(alpha: 0.65)),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _BrandLiveBadge extends StatelessWidget {
  const _BrandLiveBadge({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: BrandPalette.bgDeep.withValues(alpha: 0.75),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: BrandPalette.accentWarm.withValues(alpha: 0.6),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              color: BrandPalette.accentWarm,
            ),
          ),
          const SizedBox(width: 5),
          Text(
            label,
            style: rajdhani(
              10,
              weight: FontWeight.w700,
            ).copyWith(color: BrandPalette.white.withValues(alpha: 0.9)),
          ),
        ],
      ),
    );
  }
}

class _HomeSectionHeader extends StatelessWidget {
  const _HomeSectionHeader({required this.title, required this.style});

  final String title;
  final HomeSectionStyle style;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(
          title,
          style: inter(
            17,
            weight: FontWeight.w800,
          ).copyWith(color: BrandPalette.white),
        ),
        const Spacer(),
        // "Zote" -> Tafuta tab with every channel listed.
        InkWell(
          onTap: () => context.read<AppNav>().showAllChannels(),
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 8, 0, 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Zote',
                  style: rajdhani(
                    12,
                    weight: FontWeight.w700,
                  ).copyWith(color: BrandPalette.accent),
                ),
                const SizedBox(width: 2),
                const Icon(
                  Ionicons.chevron_forward,
                  size: 13,
                  color: BrandPalette.accent,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _ChannelRailSection extends StatelessWidget {
  const _ChannelRailSection({
    required this.title,
    required this.sectionStyle,
    required this.channels,
    required this.lockedFor,
    required this.onChannel,
  }) : tileWidth = _kHomeRailTileWidth, posterHeight = _kHomeRailPosterHeight;

  final String title;
  final HomeSectionStyle sectionStyle;
  final List<Channel> channels;
  final bool Function(Channel) lockedFor;
  final void Function(Channel) onChannel;
  final double tileWidth;
  final double posterHeight;

  @override
  Widget build(BuildContext context) {
    if (channels.isEmpty) return const SizedBox.shrink();
    final tileW = tileWidth;
    final tileH = posterHeight + 44;

    return Padding(
      padding: const EdgeInsets.only(bottom: _kHomeSectionGap),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              16,
              0,
              16,
              _kHomeSectionHeaderGap,
            ),
            child: _HomeSectionHeader(title: title, style: sectionStyle),
          ),
          SizedBox(
            height: tileH,
            child: ListView.separated(
              clipBehavior: Clip.none,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              scrollDirection: Axis.horizontal,
              itemCount: channels.length,
              separatorBuilder: (_, _) => const SizedBox(width: 12),
              itemBuilder: (context, i) {
                final ch = channels[i];
                return SizedBox(
                  width: tileW,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      ChannelCard(
                        channel: ch,
                        width: tileW,
                        posterHeight: posterHeight,
                        locked: lockedFor(ch),
                        onPress: () => onChannel(ch),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
