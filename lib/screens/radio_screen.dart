import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ionicons/ionicons.dart';
import 'package:provider/provider.dart';
import 'package:supasoka/models/radio_station.dart';
import 'package:supasoka/services/radio_catalog_service.dart';
import 'package:supasoka/services/radio_player_controller.dart';
import 'package:supasoka/theme/app_typography.dart';
import 'package:supasoka/theme/brand_palette.dart';
import 'package:supasoka/widgets/pro_shimmer.dart';
import 'package:supasoka/widgets/radio_equalizer.dart';
import 'package:supasoka/widgets/radio_now_playing_sheet.dart';

const double _kPagePad = 16.0;

const _kFilterDefs = <({String key, String label})>[
  (key: RadioFilterKey.all, label: 'Zote'),
  (key: RadioFilterKey.favorites, label: 'Pendwa'),
  (key: RadioFilterKey.music, label: 'Muziki'),
  (key: RadioFilterKey.news, label: 'Habari'),
  (key: RadioFilterKey.sports, label: 'Michezo'),
  (key: RadioFilterKey.gospel, label: 'Injili'),
  (key: RadioFilterKey.talk, label: 'Mazungumzo'),
  (key: RadioFilterKey.education, label: 'Elimu'),
];

/// Dedicated free Tanzania Radio tab rendering all 223+ stations from
/// https://radio-tanzania.com/ with an Apple Music / Spotify inspired dark
/// studio design, crisp square cover artwork, pixel-aligned grid & list views,
/// instant search, region picker, and zero payment gates.
class RadioScreen extends StatefulWidget {
  const RadioScreen({super.key});

  @override
  State<RadioScreen> createState() => _RadioScreenState();
}

class _RadioScreenState extends State<RadioScreen> {
  final _searchCtrl = TextEditingController();
  final _searchFocus = FocusNode();
  final _scrollCtrl = ScrollController();

  String _query = '';
  String _filterKey = RadioFilterKey.all;
  String? _selectedCity;
  bool _listMode = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(context.read<RadioCatalogStore>().ensureLoaded());
    });
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _searchFocus.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  List<RadioStation> _applyFilters(
    List<RadioStation> all,
    Set<String> favIds,
  ) {
    Iterable<RadioStation> list = all;
    if (_filterKey != RadioFilterKey.all) {
      list = list.where(
        (s) => s.matchesFilter(_filterKey, favoriteIds: favIds),
      );
    }
    if (_selectedCity != null && _selectedCity!.isNotEmpty) {
      final target = _selectedCity!.toLowerCase();
      list = list.where((s) => s.displayCity.toLowerCase() == target);
    }
    if (_query.trim().isNotEmpty) {
      list = list.where((s) => s.matchesQuery(_query));
    }
    return list.toList(growable: false);
  }

  void _playStation(RadioStation station, List<RadioStation> queue) {
    _searchFocus.unfocus();
    HapticFeedback.selectionClick();
    final player = context.read<RadioPlayerController>();
    unawaited(player.playOrToggleStation(station, queue: queue));
  }

  void _resetFilters() {
    _searchCtrl.clear();
    _searchFocus.unfocus();
    setState(() {
      _query = '';
      _filterKey = RadioFilterKey.all;
      _selectedCity = null;
    });
  }

  void _openCityPicker(
    BuildContext context,
    List<MapEntry<String, int>> cities,
  ) {
    _searchFocus.unfocus();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF0C1426),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetCtx) {
        return DraggableScrollableSheet(
          initialChildSize: 0.62,
          minChildSize: 0.4,
          maxChildSize: 0.88,
          expand: false,
          builder: (context, scroll) {
            final totalStations =
                cities.fold<int>(0, (sum, e) => sum + e.value);
            return Column(
              children: [
                const SizedBox(height: 10),
                Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.22),
                    borderRadius: BorderRadius.circular(99),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 16, 12),
                  child: Row(
                    children: [
                      Text(
                        'Mikoa na Miji',
                        style: inter(18, weight: FontWeight.w800).copyWith(
                          color: BrandPalette.white,
                          letterSpacing: -0.3,
                        ),
                      ),
                      const Spacer(),
                      if (_selectedCity != null)
                        TextButton(
                          onPressed: () {
                            setState(() => _selectedCity = null);
                            Navigator.of(sheetCtx).pop();
                          },
                          child: Text(
                            'Mikoa Yote',
                            style: inter(13, weight: FontWeight.w700)
                                .copyWith(color: BrandPalette.orangeRed),
                          ),
                        ),
                    ],
                  ),
                ),
                Divider(
                  height: 1,
                  color: Colors.white.withValues(alpha: 0.07),
                ),
                Expanded(
                  child: ListView.separated(
                    controller: scroll,
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
                    itemCount: cities.length + 1,
                    separatorBuilder: (_, _) => Divider(
                      height: 1,
                      color: Colors.white.withValues(alpha: 0.05),
                    ),
                    itemBuilder: (context, i) {
                      final isAll = i == 0;
                      final city = isAll ? null : cities[i - 1].key;
                      final count = isAll ? totalStations : cities[i - 1].value;
                      final active = isAll
                          ? _selectedCity == null
                          : _selectedCity == city;

                      return InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () {
                          HapticFeedback.selectionClick();
                          setState(() => _selectedCity = city);
                          Navigator.of(sheetCtx).pop();
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 13,
                          ),
                          child: Row(
                            children: [
                              Icon(
                                isAll
                                    ? Ionicons.globe_outline
                                    : Ionicons.location_outline,
                                size: 18,
                                color: active
                                    ? BrandPalette.orangeRed
                                    : BrandPalette.white
                                        .withValues(alpha: 0.52),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  isAll ? 'Mikoa Yote ya Tanzania' : city!,
                                  style: inter(
                                    14.5,
                                    weight: active
                                        ? FontWeight.w800
                                        : FontWeight.w600,
                                  ).copyWith(
                                    color: active
                                        ? BrandPalette.white
                                        : BrandPalette.white
                                            .withValues(alpha: 0.85),
                                  ),
                                ),
                              ),
                              Text(
                                '$count',
                                style: inter(13, weight: FontWeight.w700)
                                    .copyWith(
                                  color: active
                                      ? BrandPalette.orangeRed
                                      : BrandPalette.white
                                          .withValues(alpha: 0.45),
                                ),
                              ),
                              if (active) ...[
                                const SizedBox(width: 8),
                                const Icon(
                                  Ionicons.checkmark_circle,
                                  size: 18,
                                  color: BrandPalette.orangeRed,
                                ),
                              ],
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final catalog = context.watch<RadioCatalogStore>();
    final player = context.watch<RadioPlayerController>();

    final allStations = catalog.stations;
    final favIds = catalog.favoriteIds;
    final filtered = _applyFilters(allStations, favIds);
    final featured = catalog.featuredStations;
    final recents = catalog.recentStations;
    final cities = catalog.citiesByCount;

    final topInset = MediaQuery.paddingOf(context).top;
    final width = MediaQuery.sizeOf(context).width;

    // Crisp 3-column album-cover grid on standard phones, 2 on very narrow, 4-5 on tablets.
    final crossAxis = width >= 920
        ? 5
        : width >= 620
            ? 4
            : width >= 340
                ? 3
                : 2;
    const gridGap = 12.0;
    const gridRowGap = 16.0;
    final cellW = (width - _kPagePad * 2 - gridGap * (crossAxis - 1)) /
        crossAxis;
    const footerHeight = 44.0;
    final childAspect = cellW / (cellW + footerHeight);

    final isDefaultView = _query.trim().isEmpty &&
        _filterKey == RadioFilterKey.all &&
        _selectedCity == null;
    final bottomSpace = player.hasActiveStation ? 168.0 : 104.0;

    return ColoredBox(
      color: BrandPalette.bgDeep,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Subtle top ambient gradient matching Supasoka dark cinema surface
          const Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Color(0xFF0C1528),
                      BrandPalette.bgDeep,
                      BrandPalette.bgDeep,
                    ],
                    stops: [0.0, 0.34, 1.0],
                  ),
                ),
              ),
            ),
          ),
          RefreshIndicator(
            color: BrandPalette.orangeRed,
            backgroundColor: BrandPalette.bgMid,
            onRefresh: () async {
              await catalog.refreshFromWeb();
            },
            child: CustomScrollView(
              controller: _scrollCtrl,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              physics: const AlwaysScrollableScrollPhysics(
                parent: BouncingScrollPhysics(),
              ),
              slivers: [
                // 1. Clean Open-Air Editorial Header
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      _kPagePad,
                      topInset + 14,
                      _kPagePad,
                      0,
                    ),
                    child: _EditorialHeader(
                      stationCount: allStations.length,
                      refreshing: catalog.refreshing,
                      listMode: _listMode,
                      onSetListMode: (isList) {
                        if (_listMode == isList) return;
                        HapticFeedback.selectionClick();
                        setState(() => _listMode = isList);
                      },
                      onShuffle: allStations.isEmpty
                          ? null
                          : () {
                              HapticFeedback.mediumImpact();
                              final pool = filtered.isNotEmpty
                                  ? filtered
                                  : allStations;
                              unawaited(player.playRandom(pool: pool));
                            },
                    ),
                  ),
                ),

                // 2. Refined Search Bar
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(
                      _kPagePad,
                      16,
                      _kPagePad,
                      0,
                    ),
                    child: _RadioSearchField(
                      controller: _searchCtrl,
                      focusNode: _searchFocus,
                      hasQuery: _query.isNotEmpty,
                      onChanged: (v) => setState(() => _query = v),
                      onClear: () {
                        _searchCtrl.clear();
                        setState(() => _query = '');
                      },
                    ),
                  ),
                ),

                // 3. Clean Uniform Filter Strip (Regions + Categories)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: SizedBox(
                      height: 36,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        physics: const BouncingScrollPhysics(),
                        padding:
                            const EdgeInsets.symmetric(horizontal: _kPagePad),
                        children: [
                          _RegionPill(
                            selectedCity: _selectedCity,
                            onTap: () => _openCityPicker(context, cities),
                            onClear: () => setState(() => _selectedCity = null),
                          ),
                          const SizedBox(width: 8),
                          for (final def in _kFilterDefs) ...[
                            _CategoryPill(
                              label: def.key == RadioFilterKey.favorites &&
                                      favIds.isNotEmpty
                                  ? '${def.label} (${favIds.length})'
                                  : def.label,
                              active: _filterKey == def.key,
                              onTap: () {
                                HapticFeedback.selectionClick();
                                setState(() => _filterKey = def.key);
                              },
                            ),
                            const SizedBox(width: 8),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),

                // 4. Recently Played Rail (when user has listening history)
                if (isDefaultView && recents.isNotEmpty) ...[
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(
                        _kPagePad,
                        22,
                        _kPagePad,
                        10,
                      ),
                      child: _SectionHeading(
                        title: 'Ulizosikiliza',
                        count: recents.length,
                      ),
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: SizedBox(
                      height: 68,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        physics: const BouncingScrollPhysics(),
                        padding:
                            const EdgeInsets.symmetric(horizontal: _kPagePad),
                        itemCount: recents.length,
                        separatorBuilder: (_, _) => const SizedBox(width: 10),
                        itemBuilder: (context, i) {
                          final st = recents[i];
                          return _RecentRadioCard(
                            station: st,
                            isPlaying: player.isStationPlaying(st.id),
                            isBusy: player.isStationBusy(st.id),
                            onTap: () => _playStation(st, recents),
                          );
                        },
                      ),
                    ),
                  ),
                ],

                // 5. Featured Popular Stations Rail
                if (isDefaultView && featured.isNotEmpty) ...[
                  const SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        _kPagePad,
                        22,
                        _kPagePad,
                        12,
                      ),
                      child: _SectionHeading(
                        title: 'Maarufu Zaidi',
                        liveTag: true,
                      ),
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: SizedBox(
                      height: 172,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        physics: const BouncingScrollPhysics(),
                        padding:
                            const EdgeInsets.symmetric(horizontal: _kPagePad),
                        itemCount: featured.length,
                        separatorBuilder: (_, _) => const SizedBox(width: 12),
                        itemBuilder: (context, i) {
                          final st = featured[i];
                          return _FeaturedStationTile(
                            station: st,
                            isSelected: player.isStationSelected(st.id),
                            isPlaying: player.isStationPlaying(st.id),
                            isBusy: player.isStationBusy(st.id),
                            onTap: () => _playStation(st, featured),
                          );
                        },
                      ),
                    ),
                  ),
                ],

                // 6. All Stations Section Header
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      _kPagePad,
                      isDefaultView ? 22 : 18,
                      _kPagePad,
                      12,
                    ),
                    child: _SectionHeading(
                      title: _selectedCity != null
                          ? 'Redio za $_selectedCity'
                          : _filterKey == RadioFilterKey.favorites
                              ? 'Redio Zako Pendwa'
                              : _query.trim().isNotEmpty
                                  ? 'Matokeo ya "${_query.trim()}"'
                                  : 'Vituo Vyote',
                      count: filtered.length,
                      actionLabel: !isDefaultView ? 'Onyesha Zote' : null,
                      onAction: !isDefaultView ? _resetFilters : null,
                    ),
                  ),
                ),

                // 7. Skeleton / Empty State / Grid or List of All Stations
                if (!catalog.ready && allStations.isEmpty)
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      _kPagePad,
                      0,
                      _kPagePad,
                      bottomSpace,
                    ),
                    sliver: SliverGrid(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: crossAxis,
                        mainAxisSpacing: gridRowGap,
                        crossAxisSpacing: gridGap,
                        childAspectRatio: childAspect,
                      ),
                      delegate: SliverChildBuilderDelegate(
                        (_, _) => const _RadioTileSkeleton(),
                        childCount: 9,
                      ),
                    ),
                  )
                else if (filtered.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Padding(
                      padding: EdgeInsets.only(bottom: bottomSpace),
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 32),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 64,
                                height: 64,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: Colors.white.withValues(alpha: 0.05),
                                ),
                                alignment: Alignment.center,
                                child: Icon(
                                  _filterKey == RadioFilterKey.favorites
                                      ? Ionicons.heart_outline
                                      : Ionicons.radio_outline,
                                  size: 28,
                                  color:
                                      BrandPalette.white.withValues(alpha: 0.4),
                                ),
                              ),
                              const SizedBox(height: 14),
                              Text(
                                _filterKey == RadioFilterKey.favorites
                                    ? 'Bado hujaongeza redio pendwa'
                                    : 'Hakuna redio iliyopatikana',
                                textAlign: TextAlign.center,
                                style: inter(15.5, weight: FontWeight.w700)
                                    .copyWith(
                                  color:
                                      BrandPalette.white.withValues(alpha: 0.85),
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                _filterKey == RadioFilterKey.favorites
                                    ? 'Gusa alama ya moyo kwenye redio yoyote ili kuihifadhi hapa.'
                                    : 'Jaribu jina lingine, mkoa mwingine au chagua "Zote".',
                                textAlign: TextAlign.center,
                                style: inter(13, weight: FontWeight.w500)
                                    .copyWith(
                                  color:
                                      BrandPalette.white.withValues(alpha: 0.48),
                                  height: 1.35,
                                ),
                              ),
                              if (!isDefaultView) ...[
                                const SizedBox(height: 16),
                                TextButton(
                                  onPressed: _resetFilters,
                                  child: Text(
                                    'Onyesha Redio Zote',
                                    style: inter(13.5, weight: FontWeight.w700)
                                        .copyWith(color: BrandPalette.orangeRed),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  )
                else if (_listMode)
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      _kPagePad,
                      0,
                      _kPagePad,
                      bottomSpace,
                    ),
                    sliver: SliverList.separated(
                      itemCount: filtered.length,
                      separatorBuilder: (_, _) => Divider(
                        height: 1,
                        indent: 64,
                        color: Colors.white.withValues(alpha: 0.06),
                      ),
                      itemBuilder: (context, i) {
                        final st = filtered[i];
                        return _RadioListRow(
                          key: ValueKey('radio_row_${st.id}'),
                          station: st,
                          isSelected: player.isStationSelected(st.id),
                          isPlaying: player.isStationPlaying(st.id),
                          isBusy: player.isStationBusy(st.id),
                          isFavorite: favIds.contains(st.id),
                          onTap: () => _playStation(st, filtered),
                          onOpenSheet: () =>
                              unawaited(showRadioNowPlayingSheet(context)),
                          onFavorite: () {
                            HapticFeedback.selectionClick();
                            unawaited(catalog.toggleFavorite(st.id));
                          },
                        );
                      },
                    ),
                  )
                else
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      _kPagePad,
                      0,
                      _kPagePad,
                      bottomSpace,
                    ),
                    sliver: SliverGrid(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: crossAxis,
                        mainAxisSpacing: gridRowGap,
                        crossAxisSpacing: gridGap,
                        childAspectRatio: childAspect,
                      ),
                      delegate: SliverChildBuilderDelegate(
                        (context, i) {
                          final st = filtered[i];
                          return _RadioGridTile(
                            key: ValueKey('radio_card_${st.id}'),
                            station: st,
                            isSelected: player.isStationSelected(st.id),
                            isPlaying: player.isStationPlaying(st.id),
                            isBusy: player.isStationBusy(st.id),
                            isFavorite: favIds.contains(st.id),
                            onTap: () => _playStation(st, filtered),
                            onFavorite: () {
                              HapticFeedback.selectionClick();
                              unawaited(catalog.toggleFavorite(st.id));
                            },
                          );
                        },
                        childCount: filtered.length,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Clean open-air editorial title row — aligns perfectly with the 16px grid.
class _EditorialHeader extends StatelessWidget {
  const _EditorialHeader({
    required this.stationCount,
    required this.refreshing,
    required this.listMode,
    required this.onSetListMode,
    required this.onShuffle,
  });

  final int stationCount;
  final bool refreshing;
  final bool listMode;
  final ValueChanged<bool> onSetListMode;
  final VoidCallback? onShuffle;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Redio Tanzania',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: inter(23, weight: FontWeight.w900).copyWith(
                  color: BrandPalette.white,
                  letterSpacing: -0.6,
                  height: 1.1,
                ),
              ),
              const SizedBox(height: 5),
              Row(
                children: [
                  Container(
                    width: 6.5,
                    height: 6.5,
                    decoration: const BoxDecoration(
                      shape: BoxShape.circle,
                      color: Color(0xFF22C55E),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    'BURE',
                    style: inter(11.5, weight: FontWeight.w800).copyWith(
                      color: const Color(0xFF4ADE80),
                      letterSpacing: 0.4,
                    ),
                  ),
                  Text(
                    stationCount > 0
                        ? '  ·  $stationCount Vituo Live'
                        : '  ·  Vituo vyote Live',
                    style: inter(12, weight: FontWeight.w500).copyWith(
                      color: BrandPalette.white.withValues(alpha: 0.56),
                    ),
                  ),
                  if (refreshing) ...[
                    const SizedBox(width: 8),
                    const SizedBox(
                      width: 11,
                      height: 11,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.6,
                        color: BrandPalette.orangeRed,
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
        if (onShuffle != null) ...[
          Tooltip(
            message: 'Cheza Redio Nasibu',
            child: Material(
              color: const Color(0xFF111B30),
              shape: CircleBorder(
                side: BorderSide(color: Colors.white.withValues(alpha: 0.09)),
              ),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: onShuffle,
                child: const SizedBox(
                  width: 36,
                  height: 36,
                  child: Icon(
                    Ionicons.shuffle,
                    size: 17,
                    color: BrandPalette.white,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
        ],
        // Clean segmented Grid / List switcher
        Container(
          height: 36,
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: const Color(0xFF10192C),
            borderRadius: BorderRadius.circular(11),
            border: Border.all(color: Colors.white.withValues(alpha: 0.09)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _SegmentBtn(
                icon: Ionicons.grid,
                active: !listMode,
                tooltip: 'Gridi',
                onTap: () => onSetListMode(false),
              ),
              _SegmentBtn(
                icon: Ionicons.list,
                active: listMode,
                tooltip: 'Orodha',
                onTap: () => onSetListMode(true),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _SegmentBtn extends StatelessWidget {
  const _SegmentBtn({
    required this.icon,
    required this.active,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final bool active;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          width: 32,
          height: 28,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            color: active ? BrandPalette.orangeRed : Colors.transparent,
          ),
          alignment: Alignment.center,
          child: Icon(
            icon,
            size: 15,
            color: active
                ? Colors.white
                : BrandPalette.white.withValues(alpha: 0.5),
          ),
        ),
      ),
    );
  }
}

class _RadioSearchField extends StatelessWidget {
  const _RadioSearchField({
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
      height: 46,
      decoration: BoxDecoration(
        color: const Color(0xFF0F182B),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withValues(alpha: 0.09)),
      ),
      child: Row(
        children: [
          const SizedBox(width: 14),
          Icon(
            Ionicons.search_outline,
            size: 18,
            color: BrandPalette.white.withValues(alpha: 0.5),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              controller: controller,
              focusNode: focusNode,
              onChanged: onChanged,
              style: inter(14, weight: FontWeight.w500)
                  .copyWith(color: BrandPalette.white),
              cursorColor: BrandPalette.orangeRed,
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                hintText: 'Tafuta redio, mkoa au FM (mf. Clouds, 88.5)...',
                hintStyle: inter(13.5, weight: FontWeight.w400).copyWith(
                  color: BrandPalette.white.withValues(alpha: 0.38),
                ),
              ),
            ),
          ),
          if (hasQuery)
            IconButton(
              onPressed: onClear,
              icon: Icon(
                Ionicons.close_circle,
                size: 18,
                color: BrandPalette.white.withValues(alpha: 0.55),
              ),
            ),
        ],
      ),
    );
  }
}

class _RegionPill extends StatelessWidget {
  const _RegionPill({
    required this.selectedCity,
    required this.onTap,
    required this.onClear,
  });

  final String? selectedCity;
  final VoidCallback onTap;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final active = selectedCity != null;
    return Material(
      color: active ? BrandPalette.white : const Color(0xFF10192C),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(999),
        side: BorderSide(
          color: active
              ? BrandPalette.white
              : Colors.white.withValues(alpha: 0.1),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: active ? onClear : onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 13),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Ionicons.location_outline,
                size: 14,
                color: active
                    ? BrandPalette.bgDeep
                    : BrandPalette.white.withValues(alpha: 0.72),
              ),
              const SizedBox(width: 5),
              Text(
                selectedCity ?? 'Mikoa',
                style: inter(12.5, weight: FontWeight.w700).copyWith(
                  color: active
                      ? BrandPalette.bgDeep
                      : BrandPalette.white.withValues(alpha: 0.85),
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                active ? Ionicons.close : Ionicons.chevron_down,
                size: 13,
                color: active
                    ? BrandPalette.bgDeep
                    : BrandPalette.white.withValues(alpha: 0.55),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CategoryPill extends StatelessWidget {
  const _CategoryPill({
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: active ? BrandPalette.orangeRed : const Color(0xFF10192C),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(999),
        side: BorderSide(
          color: active
              ? BrandPalette.orangeRed
              : Colors.white.withValues(alpha: 0.09),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Center(
            child: Text(
              label,
              style: inter(12.5, weight: FontWeight.w700).copyWith(
                color: active
                    ? Colors.white
                    : BrandPalette.white.withValues(alpha: 0.78),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SectionHeading extends StatelessWidget {
  const _SectionHeading({
    required this.title,
    this.count,
    this.liveTag = false,
    this.actionLabel,
    this.onAction,
  });

  final String title;
  final int? count;
  final bool liveTag;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Row(
            children: [
              Flexible(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: inter(16.5, weight: FontWeight.w800).copyWith(
                    color: BrandPalette.white,
                    letterSpacing: -0.3,
                  ),
                ),
              ),
              if (count != null) ...[
                const SizedBox(width: 8),
                Text(
                  '$count',
                  style: inter(13, weight: FontWeight.w600).copyWith(
                    color: BrandPalette.white.withValues(alpha: 0.42),
                  ),
                ),
              ],
              if (liveTag) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2.5,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(6),
                    color: BrandPalette.orangeRed.withValues(alpha: 0.16),
                  ),
                  child: Text(
                    'LIVE',
                    style: inter(9.5, weight: FontWeight.w800).copyWith(
                      color: BrandPalette.orange,
                      letterSpacing: 0.6,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        if (actionLabel != null && onAction != null)
          GestureDetector(
            onTap: onAction,
            child: Text(
              actionLabel!,
              style: inter(12.5, weight: FontWeight.w700)
                  .copyWith(color: BrandPalette.orangeRed),
            ),
          ),
      ],
    );
  }
}

class _RecentRadioCard extends StatelessWidget {
  const _RecentRadioCard({
    required this.station,
    required this.isPlaying,
    required this.isBusy,
    required this.onTap,
  });

  final RadioStation station;
  final bool isPlaying;
  final bool isBusy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: isPlaying
          ? BrandPalette.orangeRed.withValues(alpha: 0.14)
          : const Color(0xFF0F182B),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: isPlaying
              ? BrandPalette.orangeRed
              : Colors.white.withValues(alpha: 0.08),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          width: 200,
          child: Padding(
            padding: const EdgeInsets.all(9),
            child: Row(
              children: [
                RadioStationArtwork(
                  station: station,
                  size: 48,
                  radius: 10,
                  isActive: isPlaying,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        station.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: inter(13, weight: FontWeight.w700).copyWith(
                          color: isPlaying
                              ? BrandPalette.orange
                              : BrandPalette.white,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Row(
                        children: [
                          if (isBusy) ...[
                            const SizedBox(
                              width: 10,
                              height: 10,
                              child: CircularProgressIndicator(
                                strokeWidth: 1.6,
                                color: BrandPalette.orange,
                              ),
                            ),
                            const SizedBox(width: 5),
                          ] else if (isPlaying) ...[
                            const RadioEqualizer(
                              active: true,
                              barCount: 3,
                              height: 10,
                              barWidth: 2,
                              gap: 1.5,
                            ),
                            const SizedBox(width: 5),
                          ],
                          Expanded(
                            child: Text(
                              station.frequency.isNotEmpty
                                  ? station.frequency
                                  : station.displayCity,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: inter(11.2, weight: FontWeight.w500)
                                  .copyWith(
                                color:
                                    BrandPalette.white.withValues(alpha: 0.52),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Clean Apple Music style horizontal showcase card: 124x124 full-bleed cover
/// artwork with perfectly aligned 2-line caption directly underneath.
class _FeaturedStationTile extends StatelessWidget {
  const _FeaturedStationTile({
    required this.station,
    required this.isSelected,
    required this.isPlaying,
    required this.isBusy,
    required this.onTap,
  });

  final RadioStation station;
  final bool isSelected;
  final bool isPlaying;
  final bool isBusy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: SizedBox(
        width: 124,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 124,
              height: 124,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  RadioStationArtwork(
                    station: station,
                    size: 124,
                    radius: 16,
                    isActive: isSelected,
                  ),
                  if (isPlaying || isBusy)
                    Positioned.fill(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(16),
                          color: Colors.black.withValues(alpha: 0.34),
                        ),
                      ),
                    ),
                  Positioned(
                    right: 8,
                    bottom: 8,
                    child: _CompactPlayBadge(
                      isSelected: isSelected,
                      isPlaying: isPlaying,
                      isBusy: isBusy,
                      size: 30,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Text(
              station.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: inter(13, weight: FontWeight.w700).copyWith(
                color: isSelected ? BrandPalette.orange : BrandPalette.white,
                height: 1.15,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              station.frequency.isNotEmpty
                  ? station.frequency
                  : station.displayCity,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: inter(11.2, weight: FontWeight.w500).copyWith(
                color: BrandPalette.white.withValues(alpha: 0.5),
                height: 1.15,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Clean 1:1 album-cover grid tile — zero boxy card clutter, razor-sharp
/// edge alignment, smooth active glow ring, and unobstructed station logos.
class _RadioGridTile extends StatelessWidget {
  const _RadioGridTile({
    super.key,
    required this.station,
    required this.isSelected,
    required this.isPlaying,
    required this.isBusy,
    required this.isFavorite,
    required this.onTap,
    required this.onFavorite,
  });

  final RadioStation station;
  final bool isSelected;
  final bool isPlaying;
  final bool isBusy;
  final bool isFavorite;
  final VoidCallback onTap;
  final VoidCallback onFavorite;

  @override
  Widget build(BuildContext context) {
    final subtitle = station.frequency.isNotEmpty
        ? station.frequency
        : station.displayCity;

    return GestureDetector(
      onTap: onTap,
      onLongPress: onFavorite,
      behavior: HitTestBehavior.opaque,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 1,
            child: Stack(
              fit: StackFit.expand,
              children: [
                RadioStationArtwork(
                  station: station,
                  radius: 15,
                  isActive: isSelected,
                ),
                // Soft dark scrim + centered equalizer only when active
                if (isPlaying || isBusy)
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(15),
                        color: Colors.black.withValues(alpha: 0.42),
                      ),
                      child: Center(
                        child: isBusy
                            ? const SizedBox(
                                width: 22,
                                height: 22,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.4,
                                  color: Colors.white,
                                ),
                              )
                            : const RadioEqualizer(
                                active: true,
                                barCount: 4,
                                height: 22,
                                barWidth: 3.4,
                                gap: 3,
                                color: Colors.white,
                                secondaryColor: BrandPalette.orange,
                              ),
                      ),
                    ),
                  ),
                // Subtle favorite toggle button top-right
                Positioned(
                  top: 6,
                  right: 6,
                  child: GestureDetector(
                    onTap: onFavorite,
                    behavior: HitTestBehavior.opaque,
                    child: Container(
                      width: 26,
                      height: 26,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Colors.black.withValues(
                          alpha: isFavorite ? 0.62 : 0.36,
                        ),
                      ),
                      alignment: Alignment.center,
                      child: Icon(
                        isFavorite ? Ionicons.heart : Ionicons.heart_outline,
                        size: 13.5,
                        color: isFavorite
                            ? const Color(0xFFFF4D6D)
                            : Colors.white.withValues(alpha: 0.8),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 7),
          Text(
            station.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: inter(12.5, weight: FontWeight.w700).copyWith(
              color: isSelected ? BrandPalette.orange : BrandPalette.white,
              height: 1.15,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: inter(10.8, weight: FontWeight.w500).copyWith(
              color: BrandPalette.white.withValues(alpha: 0.5),
              height: 1.15,
            ),
          ),
        ],
      ),
    );
  }
}

/// Clean Spotify / Apple Music style studio list row with sharp alignment.
class _RadioListRow extends StatelessWidget {
  const _RadioListRow({
    super.key,
    required this.station,
    required this.isSelected,
    required this.isPlaying,
    required this.isBusy,
    required this.isFavorite,
    required this.onTap,
    required this.onOpenSheet,
    required this.onFavorite,
  });

  final RadioStation station;
  final bool isSelected;
  final bool isPlaying;
  final bool isBusy;
  final bool isFavorite;
  final VoidCallback onTap;
  final VoidCallback onOpenSheet;
  final VoidCallback onFavorite;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: isSelected
          ? BrandPalette.orangeRed.withValues(alpha: 0.1)
          : Colors.transparent,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: isSelected ? onOpenSheet : null,
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: isSelected ? 8 : 2,
            vertical: 9,
          ),
          child: Row(
            children: [
              SizedBox(
                width: 52,
                height: 52,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    RadioStationArtwork(
                      station: station,
                      size: 52,
                      radius: 12,
                      isActive: isSelected,
                    ),
                    if (isPlaying || isBusy)
                      DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(12),
                          color: Colors.black.withValues(alpha: 0.45),
                        ),
                        child: Center(
                          child: isBusy
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const RadioEqualizer(
                                  active: true,
                                  barCount: 3,
                                  height: 15,
                                  barWidth: 2.6,
                                  gap: 2,
                                  color: Colors.white,
                                  secondaryColor: BrandPalette.orange,
                                ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      station.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: inter(14.5, weight: FontWeight.w700).copyWith(
                        color: isSelected
                            ? BrandPalette.orange
                            : BrandPalette.white,
                        height: 1.2,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      station.primaryGenreLabel != null
                          ? '${station.displaySubtitle}  ·  ${station.primaryGenreLabel}'
                          : station.displaySubtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: inter(12, weight: FontWeight.w500).copyWith(
                        color: BrandPalette.white.withValues(alpha: 0.52),
                        height: 1.2,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                onPressed: onFavorite,
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  isFavorite ? Ionicons.heart : Ionicons.heart_outline,
                  size: 19,
                  color: isFavorite
                      ? const Color(0xFFFF4D6D)
                      : BrandPalette.white.withValues(alpha: 0.45),
                ),
              ),
              const SizedBox(width: 2),
              _CompactPlayBadge(
                isSelected: isSelected,
                isPlaying: isPlaying,
                isBusy: isBusy,
                size: 34,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CompactPlayBadge extends StatelessWidget {
  const _CompactPlayBadge({
    required this.isSelected,
    required this.isPlaying,
    required this.isBusy,
    this.size = 32,
  });

  final bool isSelected;
  final bool isPlaying;
  final bool isBusy;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: isSelected ? BrandPalette.orangeGradient : null,
        color: isSelected ? null : Colors.black.withValues(alpha: 0.62),
        border: Border.all(
          color: isSelected
              ? Colors.white.withValues(alpha: 0.25)
              : Colors.white.withValues(alpha: 0.16),
        ),
      ),
      alignment: Alignment.center,
      child: isBusy
          ? SizedBox(
              width: size * 0.45,
              height: size * 0.45,
              child: const CircularProgressIndicator(
                strokeWidth: 2,
                color: Colors.white,
              ),
            )
          : Icon(
              isPlaying ? Ionicons.pause : Ionicons.play,
              size: size * 0.46,
              color: Colors.white,
            ),
    );
  }
}

class _RadioTileSkeleton extends StatelessWidget {
  const _RadioTileSkeleton();

  @override
  Widget build(BuildContext context) {
    return ProShimmer(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 1,
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(15),
                color: const Color(0xFF131D31),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Container(
            height: 11,
            width: 82,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(4),
              color: const Color(0xFF131D31),
            ),
          ),
          const SizedBox(height: 5),
          Container(
            height: 9,
            width: 54,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(4),
              color: const Color(0xFF10192B),
            ),
          ),
        ],
      ),
    );
  }
}
