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
import 'package:supasoka/widgets/channel_card.dart';
import 'package:supasoka/widgets/supasoka_loader.dart';

const _kAll = 'all';
const _kFree = 'free';
const _kPremium = 'premium';

/// Bottom-nav "Tafuta" tab: every channel in one grid, with live search and
/// category filters. "Zote" on Home lands here with nothing filtered.
class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();

  String _query = '';
  String _filterKey = _kAll;
  int _seenShowAllTick = 0;

  @override
  void initState() {
    super.initState();
    _seenShowAllTick = context.read<AppNav>().showAllTick;
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// "Zote" pressed on Home: show everything — clear query + filter, jump to top.
  void _resetToAll() {
    _controller.clear();
    _focus.unfocus();
    setState(() {
      _query = '';
      _filterKey = _kAll;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _setQuery(String v) => setState(() => _query = v);

  List<String> _filterKeys(List<Channel> channels) {
    final cats =
        channels.map((c) => c.cat).where((c) => c.isNotEmpty).toSet().toList()
          ..sort(
            (a, b) => categoryPillLabel(a).compareTo(categoryPillLabel(b)),
          );
    return [_kAll, _kFree, _kPremium, ...cats];
  }

  String _filterLabel(String key) {
    switch (key) {
      case _kAll:
        return 'Zote';
      case _kFree:
        return 'Bure';
      case _kPremium:
        return 'Premium';
      default:
        return categoryPillLabel(key);
    }
  }

  List<Channel> _filtered(List<Channel> channels, String filterKey) {
    Iterable<Channel> list = channels;
    switch (filterKey) {
      case _kAll:
        break;
      case _kFree:
        list = list.where((c) => c.free);
      case _kPremium:
        list = list.where((c) => !c.free);
      default:
        list = list.where((c) => c.cat == filterKey);
    }
    final q = _query.trim().toLowerCase();
    if (q.isNotEmpty) {
      list = list.where(
        (c) =>
            c.name.toLowerCase().contains(q) ||
            c.cat.toLowerCase().contains(q) ||
            categoryPillLabel(c.cat).toLowerCase().contains(q),
      );
    }
    return list.toList();
  }

  void _openChannel(Channel ch, bool isPremium) {
    _focus.unfocus();
    if (!ch.free && !isPremium) {
      Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => const PaymentScreen()));
    } else {
      unawaited(openChannelPlayback(context, ch.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    // "Zote" from Home bumps this tick -> reset to the full list.
    final tick = context.select<AppNav, int>((n) => n.showAllTick);
    if (tick != _seenShowAllTick) {
      _seenShowAllTick = tick;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _resetToAll();
      });
    }

    final store = context.watch<ContentStore>();
    final channels = store.channels;
    final keys = _filterKeys(channels);
    final fk = keys.contains(_filterKey) ? _filterKey : _kAll;
    final list = _filtered(channels, fk);

    final top = MediaQuery.paddingOf(context).top;
    final w = MediaQuery.sizeOf(context).width;
    const hPad = 16.0;
    const gap = 12.0;
    final crossAxis = w >= 320 ? 2 : 1;
    final cellW = crossAxis == 1 ? (w - hPad * 2) : (w - hPad * 2 - gap) / 2;
    final tileH = channelGridCellHeight(cellW);
    final searching = _query.trim().isNotEmpty;

    return ValueListenableBuilder<DateTime?>(
      valueListenable: SubscriptionStore.premiumUntilNotifier,
      builder: (context, _, _) {
        final isPremium = SubscriptionStore.isPremiumActiveLocal();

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
          child: RefreshIndicator.noSpinner(
            onRefresh: () =>
                AppLoader.run(context.read<ContentStore>().refresh),
            child: CustomScrollView(
              controller: _scroll,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(hPad, top + 16, hPad, 0),
                    child: Row(
                      children: [
                        Container(
                          width: 3,
                          height: 24,
                          decoration: const BoxDecoration(
                            gradient: BrandPalette.activeGradient,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Text(
                          'Tafuta channel',
                          style: rajdhani(
                            18,
                            weight: FontWeight.w800,
                          ).copyWith(color: BrandPalette.white),
                        ),
                      ],
                    ),
                  ),
                ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(hPad, 14, hPad, 0),
                    child: _SearchField(
                      controller: _controller,
                      focusNode: _focus,
                      hasQuery: _query.isNotEmpty,
                      onChanged: _setQuery,
                      onClear: () {
                        _controller.clear();
                        _setQuery('');
                      },
                    ),
                  ),
                ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: SizedBox(
                      height: 38,
                      child: ListView.separated(
                        padding: const EdgeInsets.symmetric(horizontal: hPad),
                        scrollDirection: Axis.horizontal,
                        itemCount: keys.length,
                        separatorBuilder: (_, _) => const SizedBox(width: 8),
                        itemBuilder: (context, i) => _FilterPill(
                          label: _filterLabel(keys[i]),
                          active: keys[i] == fk,
                          onTap: () => setState(() => _filterKey = keys[i]),
                        ),
                      ),
                    ),
                  ),
                ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(hPad, 12, hPad, 8),
                    child: Text.rich(
                      TextSpan(
                        style: rajdhani(12, weight: FontWeight.w600).copyWith(
                          color: BrandPalette.white.withValues(alpha: 0.5),
                        ),
                        children: [
                          TextSpan(
                            text: searching
                                ? '${list.length} matokeo ya '
                                : '${list.length} ${list.length == 1 ? 'channel' : 'channel zote'}',
                          ),
                          if (searching)
                            TextSpan(
                              text: '"${_query.trim()}"',
                              style: const TextStyle(
                                color: BrandPalette.accent,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                if (!store.ready && channels.isEmpty)
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(hPad, 4, hPad, 120),
                    sliver: SliverGrid(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: crossAxis,
                        mainAxisSpacing: gap,
                        crossAxisSpacing: gap,
                        childAspectRatio: cellW / tileH,
                      ),
                      delegate: SliverChildBuilderDelegate(
                        (context, i) => ChannelCardSkeleton(
                          seed: i + 1,
                          posterAspect: kChannelGridPosterAspect,
                        ),
                        childCount: 8,
                      ),
                    ),
                  )
                else if (list.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 120),
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Ionicons.search_outline,
                              size: 42,
                              color: BrandPalette.white.withValues(alpha: 0.25),
                            ),
                            const SizedBox(height: 12),
                            Text(
                              channels.isEmpty
                                  ? 'Hakuna channel bado'
                                  : 'Hakuna channel iliyopatikana',
                              style: rajdhani(15, weight: FontWeight.w700)
                                  .copyWith(
                                    color: BrandPalette.white.withValues(
                                      alpha: 0.65,
                                    ),
                                  ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              channels.isEmpty
                                  ? 'Vuta chini ili kupakia tena'
                                  : 'Jaribu jina lingine au chagua "Zote"',
                              style: rajdhani(12, weight: FontWeight.w500)
                                  .copyWith(
                                    color: BrandPalette.white.withValues(
                                      alpha: 0.4,
                                    ),
                                  ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  )
                else
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(hPad, 4, hPad, 120),
                    sliver: SliverGrid(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: crossAxis,
                        mainAxisSpacing: gap,
                        crossAxisSpacing: gap,
                        childAspectRatio: cellW / tileH,
                      ),
                      delegate: SliverChildBuilderDelegate((context, i) {
                        final ch = list[i];
                        return ChannelCard(
                          key: ValueKey('search_ch_${ch.id}'),
                          channel: ch,
                          locked: !ch.free && !isPremium,
                          compactGrid: true,
                          onPress: () => _openChannel(ch, isPremium),
                        );
                      }, childCount: list.length),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _SearchField extends StatelessWidget {
  const _SearchField({
    required this.controller,
    required this.focusNode,
    required this.hasQuery,
    required this.onChanged,
    required this.onClear,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool hasQuery;
  final ValueChanged<String> onChanged;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        color: BrandPalette.bgMid.withValues(alpha: 0.9),
        border: Border.all(color: BrandPalette.accent.withValues(alpha: 0.25)),
      ),
      child: Row(
        children: [
          const Icon(
            Ionicons.search_outline,
            size: 18,
            color: BrandPalette.accent,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              controller: controller,
              focusNode: focusNode,
              onChanged: onChanged,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => focusNode.unfocus(),
              spellCheckConfiguration: const SpellCheckConfiguration.disabled(),
              style: rajdhani(
                15,
                weight: FontWeight.w600,
              ).copyWith(color: BrandPalette.white),
              cursorColor: BrandPalette.accent,
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                hintText: 'Tafuta channel…',
                hintStyle: rajdhani(
                  15,
                  weight: FontWeight.w500,
                ).copyWith(color: BrandPalette.white.withValues(alpha: 0.35)),
              ),
            ),
          ),
          if (hasQuery)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onClear,
              child: Padding(
                padding: const EdgeInsets.all(6),
                child: Icon(
                  Ionicons.close_circle,
                  size: 18,
                  color: BrandPalette.white.withValues(alpha: 0.45),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _FilterPill extends StatelessWidget {
  const _FilterPill({
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(99),
          gradient: active ? BrandPalette.activeGradient : null,
          color: active ? null : BrandPalette.bgMid.withValues(alpha: 0.9),
          border: Border.all(
            color: active
                ? Colors.transparent
                : BrandPalette.white.withValues(alpha: 0.1),
          ),
        ),
        child: Text(
          label,
          style: rajdhani(13, weight: FontWeight.w700).copyWith(
            color: active
                ? Colors.black
                : BrandPalette.white.withValues(alpha: 0.75),
          ),
        ),
      ),
    );
  }
}
