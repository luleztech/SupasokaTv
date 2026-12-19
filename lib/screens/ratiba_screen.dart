import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ionicons/ionicons.dart';
import 'package:provider/provider.dart';
import 'package:supasoka/models/ratiba_match.dart';
import 'package:supasoka/services/ratiba_service.dart';
import 'package:supasoka/theme/app_theme.dart';
import 'package:supasoka/theme/app_typography.dart';
import 'package:supasoka/theme/brand_palette.dart';
import 'package:supasoka/widgets/pro_shimmer.dart';

enum _RatibaFilter { all, live, tanzania, upcoming, finished }

const _kSwahiliMonths = <String>[
  'Jan',
  'Feb',
  'Mac',
  'Apr',
  'Mei',
  'Jun',
  'Jul',
  'Ago',
  'Sep',
  'Okt',
  'Nov',
  'Des',
];

const _kSwahiliWeekdays = <String>[
  'Jtt', // Mon
  'Jnn', // Tue
  'Jtn', // Wed
  'Alh', // Thu
  'Ijm', // Fri
  'Jms', // Sat
  'Jpi', // Sun
];

/// LiveScore-style football schedule & live scores screen ("Ratiba") with
/// Tanzania NBC Premier League priority, real team icons, live match timeline,
/// and FCM goal push notification controls.
class RatibaScreen extends StatefulWidget {
  const RatibaScreen({super.key});

  @override
  State<RatibaScreen> createState() => _RatibaScreenState();
}

class _RatibaScreenState extends State<RatibaScreen>
    with SingleTickerProviderStateMixin {
  final _searchCtrl = TextEditingController();
  final _searchFocus = FocusNode();
  late final AnimationController _pulseCtrl;
  Timer? _livePollTimer;

  _RatibaFilter _filter = _RatibaFilter.all;
  bool _showSearch = false;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    )..repeat(reverse: true);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(context.read<RatibaStore>().ensureInitialized());
    });

    // Silently refresh live scores every 20s while the Ratiba tab is visible.
    _livePollTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      if (!mounted) return;
      final isActiveTab = context.read<AppNav>().currentTab == AppTab.ratiba;
      if (!isActiveTab) return;
      final store = context.read<RatibaStore>();
      if (store.isTodaySelected || _filter == _RatibaFilter.live || _filter == _RatibaFilter.tanzania) {
        unawaited(store.loadSelectedDate(silent: true));
      }
    });
  }

  @override
  void dispose() {
    _livePollTimer?.cancel();
    _pulseCtrl.dispose();
    _searchCtrl.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  List<DateTime> _dateStripDays() {
    final today = todayEatDate();
    return List<DateTime>.generate(
      7,
      (i) => today.add(Duration(days: i - 2)),
    );
  }

  String _dayChipTopLabel(DateTime dt, DateTime today) {
    final diff = dt.difference(today).inDays;
    if (diff == 0) return 'LEO';
    if (diff == -1) return 'JANA';
    if (diff == 1) return 'KESHO';
    return _kSwahiliWeekdays[(dt.weekday - 1).clamp(0, 6)].toUpperCase();
  }

  Future<void> _pickCustomDate(RatibaStore store) async {
    final today = todayEatDate();
    final picked = await showDatePicker(
      context: context,
      initialDate: store.selectedDate,
      firstDate: today.subtract(const Duration(days: 60)),
      lastDate: today.add(const Duration(days: 60)),
      builder: (ctx, child) {
        return Theme(
          data: Theme.of(ctx).copyWith(
            colorScheme: const ColorScheme.dark(
              primary: BrandPalette.orangeRed,
              onPrimary: Colors.white,
              surface: Color(0xFF0C1424),
              onSurface: Colors.white,
            ),
          ),
          child: child!,
        );
      },
    );
    if (picked != null && mounted) {
      HapticFeedback.selectionClick();
      unawaited(store.selectDate(picked));
    }
  }

  Future<void> _toggleGlobalGoals(RatibaStore store) async {
    HapticFeedback.selectionClick();
    await store.toggleGlobalGoalAlerts();
    if (!mounted) return;
    final enabled = store.globalGoalAlerts;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          backgroundColor: const Color(0xFF151E32),
          duration: const Duration(seconds: 2),
          content: Text(
            enabled
                ? 'Arifa za magoli LIVE zimewashwa (Ligi Kuu TZ & Ligi Kubwa)'
                : 'Arifa za magoli ya jumla zimezimwa',
            style: inter(12.5, weight: FontWeight.w600).copyWith(color: Colors.white),
          ),
        ),
      );
  }

  Future<void> _toggleMatchBell(RatibaStore store, RatibaMatch match) async {
    HapticFeedback.selectionClick();
    final following = await store.toggleMatchGoalAlert(match.id);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          backgroundColor: const Color(0xFF151E32),
          duration: const Duration(seconds: 2),
          content: Text(
            following
                ? 'Utapokea arifa za magoli: ${match.homeTeam.name} vs ${match.awayTeam.name}'
                : 'Umeondoa arifa za mechi hii',
            style: inter(12.5, weight: FontWeight.w600).copyWith(color: Colors.white),
          ),
        ),
      );
  }

  void _openMatchDetails(RatibaMatch match) {
    HapticFeedback.selectionClick();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _MatchDetailSheet(match: match),
    );
  }

  List<RatibaLeagueGroup> _filteredLeagues(RatibaDayData data) {
    final out = <RatibaLeagueGroup>[];
    for (final league in data.leagues) {
      final filtered = league.matches.where((m) {
        if (_query.trim().isNotEmpty && !m.matchesQuery(_query)) return false;
        switch (_filter) {
          case _RatibaFilter.all:
            return true;
          case _RatibaFilter.live:
            return m.isLive;
          case _RatibaFilter.tanzania:
            return m.isTanzania;
          case _RatibaFilter.upcoming:
            return m.isUpcoming;
          case _RatibaFilter.finished:
            return m.isFinished;
        }
      }).toList(growable: false);

      if (filtered.isNotEmpty) {
        out.add(RatibaLeagueGroup(
          id: league.id,
          name: league.name,
          countryName: league.countryName,
          countryCode: league.countryCode,
          badgeUrl: league.badgeUrl,
          flagUrl: league.flagUrl,
          isTanzania: league.isTanzania,
          priority: league.priority,
          liveCount: filtered.where((m) => m.isLive).length,
          matches: filtered,
        ));
      }
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<RatibaStore>();
    final data = store.currentData;
    final today = todayEatDate();
    final dateDays = _dateStripDays();
    final bottomPad = MediaQuery.paddingOf(context).bottom + 96;

    final liveCount = data?.liveCount ?? 0;
    final totalCount = data?.totalMatches ?? 0;
    final tzCount = data == null
        ? 0
        : (data.leagues.where((l) => l.isTanzania).fold<int>(0, (s, l) => s + l.matches.length) > 0
            ? data.leagues.where((l) => l.isTanzania).fold<int>(0, (s, l) => s + l.matches.length)
            : data.tanzaniaUpcoming.length);

    return SafeArea(
      bottom: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Top Header
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 14, 6),
            child: Row(
              children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'Ratiba',
                            style: inter(22, weight: FontWeight.w900).copyWith(
                              color: Colors.white,
                              letterSpacing: -0.5,
                            ),
                          ),
                          const SizedBox(width: 9),
                          if (liveCount > 0)
                            _LivePulsePill(
                              animation: _pulseCtrl,
                              label: '$liveCount LIVE',
                            )
                          else
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 3.5,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.07),
                                borderRadius: BorderRadius.circular(99),
                              ),
                              child: Text(
                                'LIVE SCORE',
                                style: inter(10, weight: FontWeight.w800).copyWith(
                                  color: Colors.white.withValues(alpha: 0.65),
                                  letterSpacing: 0.5,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                _HeaderIconBtn(
                  icon: _showSearch ? Ionicons.close_outline : Ionicons.search_outline,
                  active: _showSearch,
                  tooltip: 'Tafuta mechi',
                  onTap: () {
                    HapticFeedback.selectionClick();
                    setState(() {
                      _showSearch = !_showSearch;
                      if (!_showSearch) {
                        _searchCtrl.clear();
                        _query = '';
                        _searchFocus.unfocus();
                      }
                    });
                    if (_showSearch) {
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted) _searchFocus.requestFocus();
                      });
                    }
                  },
                ),
                const SizedBox(width: 6),
                _HeaderIconBtn(
                  icon: store.globalGoalAlerts
                      ? Ionicons.notifications
                      : Ionicons.notifications_off_outline,
                  active: store.globalGoalAlerts,
                  activeColor: BrandPalette.orangeRed,
                  tooltip: 'Arifa za Magoli',
                  onTap: () => _toggleGlobalGoals(store),
                ),
                const SizedBox(width: 6),
                _HeaderIconBtn(
                  icon: Ionicons.calendar_outline,
                  active: false,
                  tooltip: 'Chagua tarehe',
                  onTap: () => _pickCustomDate(store),
                ),
              ],
            ),
          ),

          // Collapsible Search Bar
          AnimatedSize(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
            child: _showSearch
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
                    child: TextField(
                      controller: _searchCtrl,
                      focusNode: _searchFocus,
                      onChanged: (v) => setState(() => _query = v),
                      style: inter(13.5, weight: FontWeight.w600)
                          .copyWith(color: Colors.white),
                      cursorColor: BrandPalette.orangeRed,
                      decoration: InputDecoration(
                        isDense: true,
                        filled: true,
                        fillColor: const Color(0xFF0C1424),
                        hintText: 'Tafuta timu au ligi (mf. Simba, Yanga, Arsenal)...',
                        hintStyle: inter(13, weight: FontWeight.w500).copyWith(
                          color: Colors.white.withValues(alpha: 0.36),
                        ),
                        prefixIcon: Icon(
                          Ionicons.search_outline,
                          size: 18,
                          color: Colors.white.withValues(alpha: 0.5),
                        ),
                        suffixIcon: _query.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.close_rounded, size: 17),
                                color: Colors.white54,
                                onPressed: () {
                                  _searchCtrl.clear();
                                  setState(() => _query = '');
                                },
                              )
                            : null,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 11,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide(
                            color: Colors.white.withValues(alpha: 0.08),
                          ),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide(
                            color: Colors.white.withValues(alpha: 0.08),
                          ),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: const BorderSide(
                            color: BrandPalette.orangeRed,
                            width: 1.4,
                          ),
                        ),
                      ),
                    ),
                  )
                : const SizedBox.shrink(),
          ),

          // 7-Day LiveScore Date Strip
          SizedBox(
            height: 54,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: dateDays.length,
              separatorBuilder: (_, _) => const SizedBox(width: 7),
              itemBuilder: (_, idx) {
                final dt = dateDays[idx];
                final key = formatRatibaDateKey(dt);
                final selected = key == store.selectedDateKey;
                final isToday = key == formatRatibaDateKey(today);
                return GestureDetector(
                  onTap: () {
                    HapticFeedback.selectionClick();
                    unawaited(store.selectDate(dt));
                  },
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOutCubic,
                    width: 60,
                    decoration: BoxDecoration(
                      color: selected
                          ? BrandPalette.orangeRed
                          : const Color(0xFF0C1424),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: selected
                            ? BrandPalette.orangeRed
                            : isToday
                                ? BrandPalette.orangeRed.withValues(alpha: 0.45)
                                : Colors.white.withValues(alpha: 0.07),
                      ),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          _dayChipTopLabel(dt, today),
                          style: inter(10, weight: FontWeight.w800).copyWith(
                            color: selected
                                ? Colors.white
                                : isToday
                                    ? BrandPalette.orangeRed
                                    : Colors.white.withValues(alpha: 0.5),
                            letterSpacing: 0.3,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${dt.day} ${_kSwahiliMonths[dt.month - 1]}',
                          style: inter(12, weight: FontWeight.w800).copyWith(
                            color: selected
                                ? Colors.white
                                : Colors.white.withValues(alpha: 0.88),
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),

          const SizedBox(height: 10),

          // Quick Filter Pills (All · LIVE · Ligi Kuu TZ · Upcoming · Finished)
          SizedBox(
            height: 36,
            child: ListView(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: [
                _FilterPill(
                  label: totalCount > 0 ? 'Zote ($totalCount)' : 'Zote',
                  selected: _filter == _RatibaFilter.all,
                  onTap: () => setState(() => _filter = _RatibaFilter.all),
                ),
                const SizedBox(width: 7),
                _FilterPill(
                  label: 'LIVE${liveCount > 0 ? ' ($liveCount)' : ''}',
                  selected: _filter == _RatibaFilter.live,
                  dotColor: const Color(0xFF00D26A),
                  activeColor: const Color(0xFF059669),
                  onTap: () => setState(() => _filter = _RatibaFilter.live),
                ),
                const SizedBox(width: 7),
                _FilterPill(
                  label: tzCount > 0 ? 'Ligi Kuu TZ ($tzCount)' : 'Ligi Kuu TZ',
                  selected: _filter == _RatibaFilter.tanzania,
                  leadingFlagUrl: 'https://storage.livescore.com/images/flag/tanzania.png',
                  activeColor: const Color(0xFF0D9488),
                  onTap: () => setState(() => _filter = _RatibaFilter.tanzania),
                ),
                const SizedBox(width: 7),
                _FilterPill(
                  label: 'Zijazo',
                  selected: _filter == _RatibaFilter.upcoming,
                  onTap: () => setState(() => _filter = _RatibaFilter.upcoming),
                ),
                const SizedBox(width: 7),
                _FilterPill(
                  label: 'Zilizokwisha',
                  selected: _filter == _RatibaFilter.finished,
                  onTap: () => setState(() => _filter = _RatibaFilter.finished),
                ),
              ],
            ),
          ),

          const SizedBox(height: 10),

          // Main Match Feed
          Expanded(
            child: store.loading && data == null
                ? const _RatibaSkeletonList()
                : data == null && store.error != null
                    ? _RatibaErrorView(
                        message: store.error!,
                        onRetry: () => store.loadSelectedDate(),
                      )
                    : _buildMatchFeed(store, data!, bottomPad),
          ),
        ],
      ),
    );
  }

  Widget _buildMatchFeed(RatibaStore store, RatibaDayData data, double bottomPad) {
    final filteredLeagues = _filteredLeagues(data);

    // Special dedicated view for Ligi Kuu Tanzania so Tanzania matches are ALWAYS visible
    if (_filter == _RatibaFilter.tanzania) {
      final todayTz = filteredLeagues.expand((g) => g.matches).toList();
      final upcomingTz = data.tanzaniaUpcoming
          .where((m) =>
              !todayTz.any((t) => t.id == m.id) &&
              (_query.trim().isEmpty || m.matchesQuery(_query)))
          .toList();
      final recentTz = data.tanzaniaRecent
          .where((m) =>
              !todayTz.any((t) => t.id == m.id) &&
              (_query.trim().isEmpty || m.matchesQuery(_query)))
          .toList();

      return RefreshIndicator(
        color: BrandPalette.orangeRed,
        backgroundColor: const Color(0xFF0C1424),
        onRefresh: () => store.loadSelectedDate(silent: true),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(
            parent: BouncingScrollPhysics(),
          ),
          padding: EdgeInsets.fromLTRB(16, 4, 16, bottomPad),
          children: [
            if (todayTz.isNotEmpty) ...[
              _SectionBadgeHeader(
                title: 'Mechi za Leo · Ligi Kuu Tanzania',
                flagUrl: 'https://storage.livescore.com/images/flag/tanzania.png',
                count: todayTz.length,
                isHighlight: true,
              ),
              const SizedBox(height: 8),
              _MatchGroupCard(
                matches: todayTz,
                isTanzaniaHighlight: true,
                pulseAnimation: _pulseCtrl,
                isFollowing: store.isFollowingMatch,
                onTapMatch: _openMatchDetails,
                onTapBell: (m) => _toggleMatchBell(store, m),
              ),
              const SizedBox(height: 16),
            ],
            if (upcomingTz.isNotEmpty) ...[
              _SectionBadgeHeader(
                title: 'Ratiba Ijayo · NBC Premier League',
                flagUrl: 'https://storage.livescore.com/images/flag/tanzania.png',
                count: upcomingTz.length,
                isHighlight: true,
              ),
              const SizedBox(height: 8),
              _MatchGroupCard(
                matches: upcomingTz,
                isTanzaniaHighlight: true,
                showDateUnderTime: true,
                pulseAnimation: _pulseCtrl,
                isFollowing: store.isFollowingMatch,
                onTapMatch: _openMatchDetails,
                onTapBell: (m) => _toggleMatchBell(store, m),
              ),
              const SizedBox(height: 16),
            ],
            if (recentTz.isNotEmpty) ...[
              _SectionBadgeHeader(
                title: 'Matokeo ya Hivi Karibuni · Ligi Kuu TZ',
                flagUrl: 'https://storage.livescore.com/images/flag/tanzania.png',
                count: recentTz.length,
              ),
              const SizedBox(height: 8),
              _MatchGroupCard(
                matches: recentTz,
                showDateUnderTime: true,
                pulseAnimation: _pulseCtrl,
                isFollowing: store.isFollowingMatch,
                onTapMatch: _openMatchDetails,
                onTapBell: (m) => _toggleMatchBell(store, m),
              ),
            ],
            if (todayTz.isEmpty && upcomingTz.isEmpty && recentTz.isEmpty)
              _EmptyMatchesView(
                icon: Ionicons.football_outline,
                title: 'Hakuna mechi za Ligi Kuu TZ zinazolingana',
                subtitle: 'Jaribu kufuta utafutaji au vuta chini kusasisha.',
              ),
          ],
        ),
      );
    }

    // In "Zote" view, if Tanzania League has no match on this exact date, show a
    // sleek compact card at the very top with the next upcoming Tanzania match(es)
    // so Tanzania Premier League is NEVER forgotten!
    final hasTzToday = filteredLeagues.any((l) => l.isTanzania);
    final showNextTzCard = _filter == _RatibaFilter.all &&
        _query.trim().isEmpty &&
        !hasTzToday &&
        data.tanzaniaUpcoming.isNotEmpty;

    if (filteredLeagues.isEmpty && !showNextTzCard) {
      return RefreshIndicator(
        color: BrandPalette.orangeRed,
        backgroundColor: const Color(0xFF0C1424),
        onRefresh: () => store.loadSelectedDate(silent: true),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(
            parent: BouncingScrollPhysics(),
          ),
          padding: EdgeInsets.fromLTRB(16, 40, 16, bottomPad),
          children: [
            _EmptyMatchesView(
              icon: _filter == _RatibaFilter.live
                  ? Ionicons.radio_outline
                  : Ionicons.football_outline,
              title: _filter == _RatibaFilter.live
                  ? 'Hakuna mechi LIVE kwa sasa'
                  : 'Hakuna mechi zilizopatikana',
              subtitle: _filter == _RatibaFilter.live
                  ? 'Bonyeza "Zote" kuona ratiba nzima ya leo.'
                  : 'Chagua tarehe nyingine au vuta chini kusasisha.',
              actionLabel: _filter != _RatibaFilter.all ? 'Onyesha Zote' : null,
              onAction: _filter != _RatibaFilter.all
                  ? () => setState(() => _filter = _RatibaFilter.all)
                  : null,
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      color: BrandPalette.orangeRed,
      backgroundColor: const Color(0xFF0C1424),
      onRefresh: () => store.loadSelectedDate(silent: true),
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(
          parent: BouncingScrollPhysics(),
        ),
        padding: EdgeInsets.fromLTRB(16, 4, 16, bottomPad),
        itemCount: filteredLeagues.length + (showNextTzCard ? 1 : 0),
        itemBuilder: (context, index) {
          if (showNextTzCard && index == 0) {
            final previewTz = data.tanzaniaUpcoming.take(3).toList();
            return Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: _SectionBadgeHeader(
                          title: 'Ligi Kuu Tanzania · Zinazofuata',
                          flagUrl: 'https://storage.livescore.com/images/flag/tanzania.png',
                          count: data.tanzaniaUpcoming.length,
                          isHighlight: true,
                        ),
                      ),
                      TextButton(
                        onPressed: () {
                          HapticFeedback.selectionClick();
                          setState(() => _filter = _RatibaFilter.tanzania);
                        },
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          minimumSize: const Size(0, 28),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: Text(
                          'Zote →',
                          style: inter(11.5, weight: FontWeight.w800).copyWith(
                            color: const Color(0xFF2DD4BF),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  _MatchGroupCard(
                    matches: previewTz,
                    isTanzaniaHighlight: true,
                    showDateUnderTime: true,
                    pulseAnimation: _pulseCtrl,
                    isFollowing: store.isFollowingMatch,
                    onTapMatch: _openMatchDetails,
                    onTapBell: (m) => _toggleMatchBell(store, m),
                  ),
                ],
              ),
            );
          }

          final league = filteredLeagues[showNextTzCard ? index - 1 : index];
          return Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: _LeagueSectionCard(
              league: league,
              pulseAnimation: _pulseCtrl,
              isFollowing: store.isFollowingMatch,
              onTapMatch: _openMatchDetails,
              onTapBell: (m) => _toggleMatchBell(store, m),
            ),
          );
        },
      ),
    );
  }
}

class _HeaderIconBtn extends StatelessWidget {
  const _HeaderIconBtn({
    required this.icon,
    required this.active,
    required this.tooltip,
    required this.onTap,
    this.activeColor,
  });

  final IconData icon;
  final bool active;
  final String tooltip;
  final VoidCallback onTap;
  final Color? activeColor;

  @override
  Widget build(BuildContext context) {
    final tint = activeColor ?? BrandPalette.accent;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: active ? tint.withValues(alpha: 0.18) : const Color(0xFF0C1424),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: active
                ? tint.withValues(alpha: 0.45)
                : Colors.white.withValues(alpha: 0.08),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            width: 38,
            height: 38,
            child: Icon(
              icon,
              size: 19,
              color: active ? tint : Colors.white.withValues(alpha: 0.78),
            ),
          ),
        ),
      ),
    );
  }
}

class _LivePulsePill extends StatelessWidget {
  const _LivePulsePill({required this.animation, required this.label});

  final Animation<double> animation;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8.5, vertical: 3.5),
      decoration: BoxDecoration(
        color: const Color(0xFF00D26A).withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(99),
        border: Border.all(
          color: const Color(0xFF00D26A).withValues(alpha: 0.45),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          FadeTransition(
            opacity: Tween<double>(begin: 0.35, end: 1.0).animate(animation),
            child: Container(
              width: 7,
              height: 7,
              decoration: const BoxDecoration(
                color: Color(0xFF00D26A),
                shape: BoxShape.circle,
              ),
            ),
          ),
          const SizedBox(width: 5),
          Text(
            label,
            style: inter(10.5, weight: FontWeight.w900).copyWith(
              color: const Color(0xFF34D399),
              letterSpacing: 0.4,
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
    required this.selected,
    required this.onTap,
    this.dotColor,
    this.activeColor,
    this.leadingFlagUrl,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Color? dotColor;
  final Color? activeColor;
  final String? leadingFlagUrl;

  @override
  Widget build(BuildContext context) {
    final bgActive = activeColor ?? BrandPalette.orangeRed;
    return Material(
      color: selected ? bgActive : const Color(0xFF0C1424),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(99),
        side: BorderSide(
          color: selected ? bgActive : Colors.white.withValues(alpha: 0.08),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (leadingFlagUrl != null) ...[
                ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: CachedNetworkImage(
                    imageUrl: leadingFlagUrl!,
                    width: 15,
                    height: 15,
                    fit: BoxFit.cover,
                    errorWidget: (_, _, _) => const SizedBox.shrink(),
                  ),
                ),
                const SizedBox(width: 6),
              ] else if (dotColor != null) ...[
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: selected ? Colors.white : dotColor,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 6),
              ],
              Text(
                label,
                style: inter(12, weight: FontWeight.w800).copyWith(
                  color: selected
                      ? Colors.white
                      : Colors.white.withValues(alpha: 0.78),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SectionBadgeHeader extends StatelessWidget {
  const _SectionBadgeHeader({
    required this.title,
    required this.count,
    this.flagUrl,
    this.isHighlight = false,
  });

  final String title;
  final int count;
  final String? flagUrl;
  final bool isHighlight;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        if (flagUrl != null && flagUrl!.isNotEmpty) ...[
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: CachedNetworkImage(
              imageUrl: flagUrl!,
              width: 18,
              height: 13,
              fit: BoxFit.cover,
              errorWidget: (_, _, _) => const SizedBox.shrink(),
            ),
          ),
          const SizedBox(width: 7),
        ],
        Flexible(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: inter(12.5, weight: FontWeight.w800).copyWith(
              color: isHighlight
                  ? const Color(0xFF5EEAD4)
                  : Colors.white.withValues(alpha: 0.8),
            ),
          ),
        ),
        const SizedBox(width: 6),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 2),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(99),
          ),
          child: Text(
            '$count',
            style: inter(10.5, weight: FontWeight.w800).copyWith(
              color: Colors.white70,
            ),
          ),
        ),
      ],
    );
  }
}

class _LeagueSectionCard extends StatelessWidget {
  const _LeagueSectionCard({
    required this.league,
    required this.pulseAnimation,
    required this.isFollowing,
    required this.onTapMatch,
    required this.onTapBell,
  });

  final RatibaLeagueGroup league;
  final Animation<double> pulseAnimation;
  final bool Function(String matchId) isFollowing;
  final ValueChanged<RatibaMatch> onTapMatch;
  final ValueChanged<RatibaMatch> onTapBell;

  @override
  Widget build(BuildContext context) {
    final badgeOrFlag = league.badgeUrl.isNotEmpty ? league.badgeUrl : league.flagUrl;
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF0C1424),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: league.isTanzania
              ? const Color(0xFF14B8A6).withValues(alpha: 0.4)
              : Colors.white.withValues(alpha: 0.07),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          // League Header Strip
          Container(
            padding: const EdgeInsets.fromLTRB(13, 10, 12, 10),
            color: league.isTanzania
                ? const Color(0xFF0F2929)
                : Colors.white.withValues(alpha: 0.03),
            child: Row(
              children: [
                _LeagueIconBadge(
                  imageUrl: badgeOrFlag,
                  fallbackFlagUrl: league.flagUrl,
                  isTanzania: league.isTanzania,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        league.countryName.toUpperCase(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: inter(9.5, weight: FontWeight.w800).copyWith(
                          color: league.isTanzania
                              ? const Color(0xFF5EEAD4)
                              : Colors.white.withValues(alpha: 0.45),
                          letterSpacing: 0.7,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        league.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: inter(13, weight: FontWeight.w800).copyWith(
                          color: Colors.white,
                        ),
                      ),
                    ],
                  ),
                ),
                if (league.liveCount > 0) ...[
                  const SizedBox(width: 8),
                  _LivePulsePill(
                    animation: pulseAnimation,
                    label: '${league.liveCount} LIVE',
                  ),
                ],
              ],
            ),
          ),
          Divider(height: 1, color: Colors.white.withValues(alpha: 0.06)),
          for (var i = 0; i < league.matches.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                indent: 14,
                endIndent: 14,
                color: Colors.white.withValues(alpha: 0.05),
              ),
            _MatchRow(
              match: league.matches[i],
              pulseAnimation: pulseAnimation,
              following: isFollowing(league.matches[i].id),
              onTap: () => onTapMatch(league.matches[i]),
              onTapBell: () => onTapBell(league.matches[i]),
            ),
          ],
        ],
      ),
    );
  }
}

class _MatchGroupCard extends StatelessWidget {
  const _MatchGroupCard({
    required this.matches,
    required this.pulseAnimation,
    required this.isFollowing,
    required this.onTapMatch,
    required this.onTapBell,
    this.isTanzaniaHighlight = false,
    this.showDateUnderTime = false,
  });

  final List<RatibaMatch> matches;
  final Animation<double> pulseAnimation;
  final bool Function(String matchId) isFollowing;
  final ValueChanged<RatibaMatch> onTapMatch;
  final ValueChanged<RatibaMatch> onTapBell;
  final bool isTanzaniaHighlight;
  final bool showDateUnderTime;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF0C1424),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isTanzaniaHighlight
              ? const Color(0xFF14B8A6).withValues(alpha: 0.35)
              : Colors.white.withValues(alpha: 0.07),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (var i = 0; i < matches.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                indent: 14,
                endIndent: 14,
                color: Colors.white.withValues(alpha: 0.05),
              ),
            _MatchRow(
              match: matches[i],
              pulseAnimation: pulseAnimation,
              following: isFollowing(matches[i].id),
              showDateUnderTime: showDateUnderTime,
              onTap: () => onTapMatch(matches[i]),
              onTapBell: () => onTapBell(matches[i]),
            ),
          ],
        ],
      ),
    );
  }
}

class _MatchRow extends StatelessWidget {
  const _MatchRow({
    required this.match,
    required this.pulseAnimation,
    required this.following,
    required this.onTap,
    required this.onTapBell,
    this.showDateUnderTime = false,
  });

  final RatibaMatch match;
  final Animation<double> pulseAnimation;
  final bool following;
  final VoidCallback onTap;
  final VoidCallback onTapBell;
  final bool showDateUnderTime;

  String _shortDate(String dateKey) {
    final parts = dateKey.split('-');
    if (parts.length != 3) return '';
    final m = int.tryParse(parts[1]) ?? 1;
    final d = int.tryParse(parts[2]) ?? 1;
    return '$d ${_kSwahiliMonths[(m - 1).clamp(0, 11)]}';
  }

  @override
  Widget build(BuildContext context) {
    final isLive = match.isLive;
    final statusColor = isLive
        ? const Color(0xFF00D26A)
        : match.isPostponed
            ? BrandPalette.accentWarm
            : Colors.white.withValues(alpha: match.isUpcoming ? 0.85 : 0.45);

    final statusLabel = isLive
        ? match.statusText
        : match.isUpcoming
            ? match.kickoffTime
            : match.statusText;

    return Material(
      color: isLive
          ? const Color(0xFF00D26A).withValues(alpha: 0.045)
          : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        splashColor: Colors.white.withValues(alpha: 0.05),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 11, 8, 11),
          child: Row(
            children: [
              // Live accent bar + time/minute column
              if (isLive)
                FadeTransition(
                  opacity: Tween<double>(begin: 0.35, end: 1.0)
                      .animate(pulseAnimation),
                  child: Container(
                    width: 3,
                    height: 36,
                    margin: const EdgeInsets.only(right: 8),
                    decoration: BoxDecoration(
                      color: const Color(0xFF00D26A),
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                ),
              SizedBox(
                width: 46,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      statusLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: inter(11.5, weight: FontWeight.w800).copyWith(
                        color: statusColor,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    if (showDateUnderTime && !isLive) ...[
                      const SizedBox(height: 2),
                      Text(
                        _shortDate(match.dateKey),
                        maxLines: 1,
                        style: inter(9.5, weight: FontWeight.w600).copyWith(
                          color: Colors.white.withValues(alpha: 0.4),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              Container(
                width: 1,
                height: 36,
                margin: const EdgeInsets.symmetric(horizontal: 9),
                color: Colors.white.withValues(alpha: 0.06),
              ),

              // Teams + Real Icons + Scores
              Expanded(
                child: Column(
                  children: [
                    _TeamScoreLine(
                      team: match.homeTeam,
                      score: match.homeScore,
                      isLive: isLive,
                      isWinner: match.homeWinning,
                      isFinished: match.isFinished,
                    ),
                    const SizedBox(height: 7),
                    _TeamScoreLine(
                      team: match.awayTeam,
                      score: match.awayScore,
                      isLive: isLive,
                      isWinner: match.awayWinning,
                      isFinished: match.isFinished,
                    ),
                  ],
                ),
              ),

              // Goal Alert Bell per match
              IconButton(
                onPressed: onTapBell,
                tooltip: following ? 'Ondoa arifa ya magoli' : 'Arifa ya magoli',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                icon: Icon(
                  following
                      ? Ionicons.notifications
                      : Ionicons.notifications_outline,
                  size: 17,
                  color: following
                      ? BrandPalette.orangeRed
                      : Colors.white.withValues(alpha: 0.3),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TeamScoreLine extends StatelessWidget {
  const _TeamScoreLine({
    required this.team,
    required this.score,
    required this.isLive,
    required this.isWinner,
    required this.isFinished,
  });

  final RatibaTeam team;
  final int? score;
  final bool isLive;
  final bool isWinner;
  final bool isFinished;

  @override
  Widget build(BuildContext context) {
    final nameColor = isFinished && !isWinner
        ? Colors.white.withValues(alpha: 0.65)
        : Colors.white;
    final scoreColor = isLive
        ? const Color(0xFF34D399)
        : isWinner
            ? Colors.white
            : Colors.white.withValues(alpha: 0.65);

    return Row(
      children: [
        _TeamCrest(team: team, size: 22),
        const SizedBox(width: 9),
        Expanded(
          child: Text(
            team.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: inter(
              13.5,
              weight: isWinner || isLive ? FontWeight.w800 : FontWeight.w600,
            ).copyWith(color: nameColor),
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: 24,
          child: Text(
            score != null ? '$score' : '–',
            textAlign: TextAlign.right,
            style: inter(14.5, weight: FontWeight.w900).copyWith(
              color: score != null
                  ? scoreColor
                  : Colors.white.withValues(alpha: 0.28),
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}

class _TeamCrest extends StatelessWidget {
  const _TeamCrest({required this.team, this.size = 24});

  final RatibaTeam team;
  final double size;

  @override
  Widget build(BuildContext context) {
    if (team.logoUrl.isEmpty) {
      return _fallbackShield();
    }
    return SizedBox(
      width: size,
      height: size,
      child: CachedNetworkImage(
        imageUrl: team.logoUrl,
        width: size,
        height: size,
        fit: BoxFit.contain,
        memCacheWidth: (size * 3).round(),
        placeholder: (_, _) => Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.06),
            shape: BoxShape.circle,
          ),
        ),
        errorWidget: (_, _, _) => _fallbackShield(),
      ),
    );
  }

  Widget _fallbackShield() {
    final bg = team.accentColor;
    final abbr = team.shortName.length > 2
        ? team.shortName.substring(0, 2)
        : team.shortName;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: bg.withValues(alpha: 0.22),
        shape: BoxShape.circle,
        border: Border.all(color: bg.withValues(alpha: 0.6), width: 1),
      ),
      alignment: Alignment.center,
      child: Text(
        abbr,
        style: inter(size * 0.36, weight: FontWeight.w900).copyWith(
          color: Colors.white,
          height: 1,
        ),
      ),
    );
  }
}

class _LeagueIconBadge extends StatelessWidget {
  const _LeagueIconBadge({
    required this.imageUrl,
    required this.fallbackFlagUrl,
    required this.isTanzania,
  });

  final String imageUrl;
  final String fallbackFlagUrl;
  final bool isTanzania;

  @override
  Widget build(BuildContext context) {
    Widget fallbackIcon() => Container(
          width: 26,
          height: 26,
          decoration: BoxDecoration(
            color: isTanzania
                ? const Color(0xFF14B8A6).withValues(alpha: 0.2)
                : Colors.white.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(8),
          ),
          alignment: Alignment.center,
          child: Icon(
            Ionicons.trophy_outline,
            size: 14,
            color: isTanzania ? const Color(0xFF5EEAD4) : Colors.white70,
          ),
        );

    if (imageUrl.isEmpty) return fallbackIcon();

    return Container(
      width: 26,
      height: 26,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
      ),
      child: CachedNetworkImage(
        imageUrl: imageUrl,
        fit: BoxFit.contain,
        memCacheWidth: 72,
        errorWidget: (_, _, _) => fallbackFlagUrl.isNotEmpty && fallbackFlagUrl != imageUrl
            ? CachedNetworkImage(
                imageUrl: fallbackFlagUrl,
                fit: BoxFit.cover,
                errorWidget: (_, _, _) => fallbackIcon(),
              )
            : fallbackIcon(),
      ),
    );
  }
}

class _MatchDetailSheet extends StatefulWidget {
  const _MatchDetailSheet({required this.match});
  final RatibaMatch match;

  @override
  State<_MatchDetailSheet> createState() => _MatchDetailSheetState();
}

class _MatchDetailSheetState extends State<_MatchDetailSheet> {
  List<RatibaIncident>? _incidents;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final list = await context.read<RatibaStore>().fetchIncidents(
          widget.match.id,
          force: widget.match.isLive,
        );
    if (!mounted) return;
    setState(() {
      _incidents = list;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<RatibaStore>();
    final m = widget.match;
    final following = store.isFollowingMatch(m.id);
    final safeBottom = MediaQuery.paddingOf(context).bottom;

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.82,
      ),
      decoration: BoxDecoration(
        color: const Color(0xFF0A101D),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
        border: Border(
          top: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 10),
          Container(
            width: 38,
            height: 4,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(99),
            ),
          ),
          // League bar
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 12, 12, 8),
            child: Row(
              children: [
                _LeagueIconBadge(
                  imageUrl: m.leagueBadgeUrl.isNotEmpty
                      ? m.leagueBadgeUrl
                      : m.countryFlagUrl,
                  fallbackFlagUrl: m.countryFlagUrl,
                  isTanzania: m.isTanzania,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        m.leagueName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: inter(13.5, weight: FontWeight.w800)
                            .copyWith(color: Colors.white),
                      ),
                      Text(
                        '${m.countryName} · ${m.dateKey}',
                        style: inter(11, weight: FontWeight.w600).copyWith(
                          color: Colors.white.withValues(alpha: 0.5),
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: Icon(
                    Icons.close_rounded,
                    color: Colors.white.withValues(alpha: 0.65),
                  ),
                ),
              ],
            ),
          ),

          // Big Scoreboard Card
          Container(
            margin: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
            decoration: BoxDecoration(
              color: const Color(0xFF111A2E),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: m.isLive
                    ? const Color(0xFF00D26A).withValues(alpha: 0.4)
                    : Colors.white.withValues(alpha: 0.08),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    children: [
                      _TeamCrest(team: m.homeTeam, size: 48),
                      const SizedBox(height: 8),
                      Text(
                        m.homeTeam.name,
                        maxLines: 2,
                        textAlign: TextAlign.center,
                        overflow: TextOverflow.ellipsis,
                        style: inter(12.5, weight: FontWeight.w800)
                            .copyWith(color: Colors.white, height: 1.2),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Column(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: m.isLive
                              ? const Color(0xFF00D26A).withValues(alpha: 0.2)
                              : Colors.white.withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(99),
                        ),
                        child: Text(
                          m.isLive
                              ? m.statusText
                              : m.isUpcoming
                                  ? '${m.kickoffTime} EAT'
                                  : m.statusText,
                          style: inter(10.5, weight: FontWeight.w900).copyWith(
                            color: m.isLive
                                ? const Color(0xFF34D399)
                                : Colors.white.withValues(alpha: 0.8),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        m.homeScore != null && m.awayScore != null
                            ? '${m.homeScore}  -  ${m.awayScore}'
                            : 'VS',
                        style: inter(26, weight: FontWeight.w900).copyWith(
                          color: Colors.white,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      if (m.halfTimeHome != null && m.halfTimeAway != null) ...[
                        const SizedBox(height: 3),
                        Text(
                          'HT ${m.halfTimeHome} - ${m.halfTimeAway}',
                          style: inter(11, weight: FontWeight.w700).copyWith(
                            color: Colors.white.withValues(alpha: 0.48),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                Expanded(
                  child: Column(
                    children: [
                      _TeamCrest(team: m.awayTeam, size: 48),
                      const SizedBox(height: 8),
                      Text(
                        m.awayTeam.name,
                        maxLines: 2,
                        textAlign: TextAlign.center,
                        overflow: TextOverflow.ellipsis,
                        style: inter(12.5, weight: FontWeight.w800)
                            .copyWith(color: Colors.white, height: 1.2),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          // Goal Push Alert CTA
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: SizedBox(
              width: double.infinity,
              height: 44,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: following
                      ? const Color(0xFF1E293B)
                      : BrandPalette.orangeRed,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(13),
                    side: following
                        ? BorderSide(
                            color: BrandPalette.orangeRed.withValues(alpha: 0.55),
                          )
                        : BorderSide.none,
                  ),
                ),
                onPressed: () => store.toggleMatchGoalAlert(m.id),
                icon: Icon(
                  following
                      ? Ionicons.notifications
                      : Ionicons.notifications_outline,
                  size: 18,
                  color: following ? BrandPalette.orangeRed : Colors.white,
                ),
                label: Text(
                  following
                      ? 'Unapokea Arifa za Magoli · Bonyeza Kuondoa'
                      : 'Washa Arifa za Magoli kwa Mechi Hii',
                  style: inter(12.5, weight: FontWeight.w800),
                ),
              ),
            ),
          ),

          const SizedBox(height: 14),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'MATUKIO YA MECHI (MAGOLI & KADI)',
                style: inter(10.5, weight: FontWeight.w800).copyWith(
                  color: Colors.white.withValues(alpha: 0.5),
                  letterSpacing: 0.7,
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),

          Flexible(
            child: _loading
                ? const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(
                      child: CircularProgressIndicator(
                        strokeWidth: 2.2,
                        color: BrandPalette.orangeRed,
                      ),
                    ),
                  )
                : (_incidents == null || _incidents!.isEmpty)
                    ? Padding(
                        padding: EdgeInsets.fromLTRB(20, 14, 20, safeBottom + 24),
                        child: Text(
                          m.isUpcoming
                              ? 'Mechi bado haijaanza. Washa arifa juu ili upate taarifa goli linapofungwa.'
                              : 'Hakuna matukio yaliyorekodiwa bado.',
                          textAlign: TextAlign.center,
                          style: inter(12.5, weight: FontWeight.w500).copyWith(
                            color: Colors.white.withValues(alpha: 0.5),
                          ),
                        ),
                      )
                    : ListView.separated(
                        shrinkWrap: true,
                        physics: const BouncingScrollPhysics(),
                        padding: EdgeInsets.fromLTRB(16, 4, 16, safeBottom + 20),
                        itemCount: _incidents!.length,
                        separatorBuilder: (_, _) => Divider(
                          height: 1,
                          color: Colors.white.withValues(alpha: 0.05),
                        ),
                        itemBuilder: (_, idx) {
                          final inc = _incidents![idx];
                          return _IncidentRow(incident: inc);
                        },
                      ),
          ),
        ],
      ),
    );
  }
}

class _IncidentRow extends StatelessWidget {
  const _IncidentRow({required this.incident});
  final RatibaIncident incident;

  Widget _badge() {
    switch (incident.type) {
      case 'goal':
      case 'penalty':
      case 'own_goal':
        return const Icon(
          Ionicons.football,
          size: 16,
          color: Color(0xFF34D399),
        );
      case 'yellow':
        return Container(
          width: 11,
          height: 15,
          decoration: BoxDecoration(
            color: const Color(0xFFFACC15),
            borderRadius: BorderRadius.circular(2.5),
          ),
        );
      case 'red':
        return Container(
          width: 11,
          height: 15,
          decoration: BoxDecoration(
            color: const Color(0xFFEF4444),
            borderRadius: BorderRadius.circular(2.5),
          ),
        );
      default:
        return const Icon(
          Icons.close_rounded,
          size: 15,
          color: Color(0xFFF87171),
        );
    }
  }

  String _tag() {
    if (incident.type == 'penalty') return ' (Pen)';
    if (incident.type == 'own_goal') return ' (OG)';
    if (incident.type == 'missed_penalty') return ' (Pen imekosa)';
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final isHome = incident.teamSide == 'home';
    final nameText = Column(
      crossAxisAlignment:
          isHome ? CrossAxisAlignment.start : CrossAxisAlignment.end,
      children: [
        Text(
          '${incident.playerName.isEmpty ? 'Tukio' : incident.playerName}${_tag()}',
          style: inter(13, weight: incident.isGoal ? FontWeight.w800 : FontWeight.w600)
              .copyWith(color: Colors.white),
        ),
        if (incident.assistName.isNotEmpty)
          Text(
            'Pasi: ${incident.assistName}',
            style: inter(11, weight: FontWeight.w500).copyWith(
              color: Colors.white.withValues(alpha: 0.48),
            ),
          ),
      ],
    );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 4),
      child: Row(
        children: [
          if (isHome) ...[
            SizedBox(
              width: 38,
              child: Text(
                incident.minute,
                style: inter(11.5, weight: FontWeight.w800).copyWith(
                  color: incident.isGoal
                      ? const Color(0xFF34D399)
                      : Colors.white.withValues(alpha: 0.6),
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            _badge(),
            const SizedBox(width: 9),
            Expanded(child: nameText),
            if (incident.scoreAfter.isNotEmpty)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                decoration: BoxDecoration(
                  color: const Color(0xFF00D26A).withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  incident.scoreAfter,
                  style: inter(11, weight: FontWeight.w900)
                      .copyWith(color: const Color(0xFF34D399)),
                ),
              ),
          ] else ...[
            if (incident.scoreAfter.isNotEmpty)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                decoration: BoxDecoration(
                  color: const Color(0xFF00D26A).withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  incident.scoreAfter,
                  style: inter(11, weight: FontWeight.w900)
                      .copyWith(color: const Color(0xFF34D399)),
                ),
              ),
            Expanded(child: nameText),
            const SizedBox(width: 9),
            _badge(),
            SizedBox(
              width: 38,
              child: Text(
                incident.minute,
                textAlign: TextAlign.right,
                style: inter(11.5, weight: FontWeight.w800).copyWith(
                  color: incident.isGoal
                      ? const Color(0xFF34D399)
                      : Colors.white.withValues(alpha: 0.6),
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _RatibaSkeletonList extends StatelessWidget {
  const _RatibaSkeletonList();

  @override
  Widget build(BuildContext context) {
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 100),
      itemCount: 4,
      separatorBuilder: (_, _) => const SizedBox(height: 12),
      itemBuilder: (_, _) => ProShimmer(
        child: Container(
          height: 148,
          decoration: BoxDecoration(
            color: const Color(0xFF0C1424),
            borderRadius: BorderRadius.circular(18),
          ),
        ),
      ),
    );
  }
}

class _RatibaErrorView extends StatelessWidget {
  const _RatibaErrorView({required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Ionicons.cloud_offline_outline,
              size: 42,
              color: Colors.white.withValues(alpha: 0.45),
            ),
            const SizedBox(height: 12),
            Text(
              message,
              textAlign: TextAlign.center,
              style: inter(13.5, weight: FontWeight.w600).copyWith(
                color: Colors.white.withValues(alpha: 0.72),
              ),
            ),
            const SizedBox(height: 14),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: BrandPalette.orangeRed,
                foregroundColor: Colors.white,
              ),
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Jaribu Tena'),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyMatchesView extends StatelessWidget {
  const _EmptyMatchesView({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 30),
      decoration: BoxDecoration(
        color: const Color(0xFF0C1424),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white.withValues(alpha: 0.07)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 38, color: Colors.white.withValues(alpha: 0.35)),
          const SizedBox(height: 12),
          Text(
            title,
            textAlign: TextAlign.center,
            style: inter(15, weight: FontWeight.w800).copyWith(color: Colors.white),
          ),
          const SizedBox(height: 5),
          Text(
            subtitle,
            textAlign: TextAlign.center,
            style: inter(12.5, weight: FontWeight.w500).copyWith(
              color: Colors.white.withValues(alpha: 0.55),
            ),
          ),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(height: 14),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: BrandPalette.orangeRed,
                foregroundColor: Colors.white,
              ),
              onPressed: onAction,
              child: Text(actionLabel!),
            ),
          ],
        ],
      ),
    );
  }
}
