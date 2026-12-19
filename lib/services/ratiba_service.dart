import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:supasoka/config/api_config.dart';
import 'package:supasoka/models/ratiba_match.dart';
import 'package:supasoka/services/push_notification_service.dart';

const _kLiveScoreBase = 'https://prod-public-api.livescore.com/v1/api/app';
const _kTeamIconBase = 'https://storage.livescore.com/images/team/medium/';
const _kCompBadgeBase = 'https://storage.livescore.com/images/competition/high/';
const _kFlagBase = 'https://storage.livescore.com/images/flag/';

String formatRatibaDateKey(DateTime dt) {
  final y = dt.year.toString().padLeft(4, '0');
  final m = dt.month.toString().padLeft(2, '0');
  final d = dt.day.toString().padLeft(2, '0');
  return '$y-$m-$d';
}

DateTime todayEatDate() {
  final utc = DateTime.now().toUtc().add(const Duration(hours: 3));
  return DateTime(utc.year, utc.month, utc.day);
}

class RatibaStore extends ChangeNotifier {
  final Map<String, RatibaDayData> _byDate = {};
  final Map<String, List<RatibaIncident>> _incidentsByMatch = {};

  DateTime _selectedDate = todayEatDate();
  bool _loading = false;
  bool _refreshing = false;
  String? _error;

  bool _globalGoalAlerts = true;
  Set<String> _followedMatchIds = <String>{};
  bool _prefsLoaded = false;

  DateTime get selectedDate => _selectedDate;
  String get selectedDateKey => formatRatibaDateKey(_selectedDate);
  bool get isTodaySelected => selectedDateKey == formatRatibaDateKey(todayEatDate());
  bool get loading => _loading;
  bool get refreshing => _refreshing;
  String? get error => _error;
  RatibaDayData? get currentData => _byDate[selectedDateKey];
  bool get globalGoalAlerts => _globalGoalAlerts;
  Set<String> get followedMatchIds => _followedMatchIds;

  bool isFollowingMatch(String matchId) => _followedMatchIds.contains(matchId);

  static String get _origin => apiConfigUrl.replaceAll(RegExp(r'/$'), '');

  Future<void> ensureInitialized() async {
    if (!_prefsLoaded) {
      _prefsLoaded = true;
      _globalGoalAlerts = await PushNotificationService.isGlobalGoalAlertsEnabled();
      _followedMatchIds = await PushNotificationService.getFollowedMatchIds();
      notifyListeners();
    }
    if (currentData == null && !_loading) {
      await loadSelectedDate();
    }
  }

  Future<void> selectDate(DateTime date) async {
    final normalized = DateTime(date.year, date.month, date.day);
    if (formatRatibaDateKey(normalized) == selectedDateKey) return;
    _selectedDate = normalized;
    _error = null;
    notifyListeners();
    await loadSelectedDate(silent: _byDate.containsKey(selectedDateKey));
  }

  Future<void> loadSelectedDate({bool silent = false}) async {
    final key = selectedDateKey;
    if (!silent && !_byDate.containsKey(key)) {
      _loading = true;
      _error = null;
      notifyListeners();
    } else {
      _refreshing = true;
      notifyListeners();
    }

    try {
      RatibaDayData? fetched = await _fetchFromBackend(key);
      fetched ??= await _fetchDirectFallback(key);
      if (fetched != null) {
        _byDate[key] = fetched;
        _error = null;
      } else if (!_byDate.containsKey(key)) {
        _error = 'Imeshindwa kupakia ratiba ya mechi. Jaribu tena.';
      }
    } catch (_) {
      if (!_byDate.containsKey(key)) {
        _error = 'Hakuna mtandao au seva haijaitika. Jaribu tena.';
      }
    } finally {
      _loading = false;
      _refreshing = false;
      notifyListeners();
    }
  }

  Future<void> toggleGlobalGoalAlerts() async {
    final next = !_globalGoalAlerts;
    _globalGoalAlerts = next;
    notifyListeners();
    await PushNotificationService.setGlobalGoalAlertsEnabled(next);
  }

  Future<bool> toggleMatchGoalAlert(String matchId) async {
    final nowFollowing = await PushNotificationService.toggleMatchGoalAlert(matchId);
    _followedMatchIds = await PushNotificationService.getFollowedMatchIds();
    notifyListeners();
    return nowFollowing;
  }

  Future<List<RatibaIncident>> fetchIncidents(String matchId, {bool force = false}) async {
    if (!force && _incidentsByMatch.containsKey(matchId)) {
      return _incidentsByMatch[matchId]!;
    }
    List<RatibaIncident>? result = await _fetchIncidentsFromBackend(matchId);
    result ??= await _fetchIncidentsDirect(matchId);
    final list = result ?? const <RatibaIncident>[];
    _incidentsByMatch[matchId] = list;
    return list;
  }

  Future<RatibaDayData?> _fetchFromBackend(String dateKey) async {
    try {
      final uri = Uri.parse('$_origin/api/v1/public/ratiba').replace(
        queryParameters: {'date': dateKey},
      );
      final res = await http
          .get(
            uri,
            headers: const {
              'Accept': 'application/json',
              'Cache-Control': 'no-cache',
            },
          )
          .timeout(const Duration(seconds: 10));
      if (res.statusCode < 200 || res.statusCode >= 300) return null;
      final decoded = jsonDecode(utf8.decode(res.bodyBytes));
      if (decoded is! Map || decoded['ok'] != true) return null;
      return RatibaDayData.fromJson(Map<String, dynamic>.from(decoded));
    } catch (_) {
      return null;
    }
  }

  Future<List<RatibaIncident>?> _fetchIncidentsFromBackend(String matchId) async {
    try {
      final uri = Uri.parse(
        '$_origin/api/v1/public/ratiba/matches/${Uri.encodeComponent(matchId)}/incidents',
      );
      final res = await http
          .get(uri, headers: const {'Accept': 'application/json'})
          .timeout(const Duration(seconds: 8));
      if (res.statusCode < 200 || res.statusCode >= 300) return null;
      final decoded = jsonDecode(utf8.decode(res.bodyBytes));
      if (decoded is! Map || decoded['ok'] != true) return null;
      final raw = decoded['incidents'];
      if (raw is! List) return const <RatibaIncident>[];
      return raw
          .whereType<Map>()
          .map((e) => RatibaIncident.fromJson(Map<String, dynamic>.from(e)))
          .toList(growable: false);
    } catch (_) {
      return null;
    }
  }

  // ─── Direct LiveScore Fallback (if backend rollout is pending) ─────────────

  Future<RatibaDayData?> _fetchDirectFallback(String dateKey) async {
    try {
      final compact = dateKey.replaceAll('-', '');
      final dayUri = Uri.parse('$_kLiveScoreBase/date/soccer/$compact/3?locale=en&MD=1');
      final tzUri = Uri.parse('$_kLiveScoreBase/stage/soccer/tanzania/premier-league/3?locale=en');
      final headers = const {
        'Accept': 'application/json',
        'User-Agent': 'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36',
      };

      final results = await Future.wait<http.Response?>([
        http.get(dayUri, headers: headers).timeout(const Duration(seconds: 10)).catchError((_) => http.Response('', 599)),
        http.get(tzUri, headers: headers).timeout(const Duration(seconds: 10)).catchError((_) => http.Response('', 599)),
      ]);

      final dayMatches = <RatibaMatch>[];
      if (results[0] != null && results[0]!.statusCode == 200) {
        final decoded = jsonDecode(utf8.decode(results[0]!.bodyBytes));
        if (decoded is Map && decoded['Stages'] is List) {
          dayMatches.addAll(_parseDirectStages(decoded['Stages'] as List));
        }
      }

      final tzMatches = <RatibaMatch>[];
      if (results[1] != null && results[1]!.statusCode == 200) {
        final decoded = jsonDecode(utf8.decode(results[1]!.bodyBytes));
        if (decoded is Map && decoded['Stages'] is List) {
          tzMatches.addAll(_parseDirectStages(decoded['Stages'] as List));
        }
      }

      if (dayMatches.isEmpty && tzMatches.isEmpty) return null;

      final byId = <String, RatibaMatch>{};
      for (final m in dayMatches) {
        byId[m.id] = m;
      }
      for (final tz in tzMatches) {
        if (tz.dateKey == dateKey) {
          byId[tz.id] = tz;
        }
      }

      final merged = byId.values.toList(growable: false);
      final groups = _groupDirectMatches(merged);

      final tzUpcoming = tzMatches
          .where((m) => m.isLive || m.isUpcoming)
          .toList()
        ..sort((a, b) => a.startEpochMs.compareTo(b.startEpochMs));

      final tzRecent = tzMatches.where((m) => m.isFinished).toList()
        ..sort((a, b) => b.startEpochMs.compareTo(a.startEpochMs));

      return RatibaDayData(
        date: dateKey,
        serverNowMs: DateTime.now().millisecondsSinceEpoch,
        liveCount: merged.where((m) => m.isLive).length,
        totalMatches: merged.length,
        leagues: groups,
        tanzaniaUpcoming: tzUpcoming.take(24).toList(growable: false),
        tanzaniaRecent: tzRecent.take(20).toList(growable: false),
      );
    } catch (_) {
      return null;
    }
  }

  Future<List<RatibaIncident>?> _fetchIncidentsDirect(String matchId) async {
    try {
      final uri = Uri.parse(
        '$_kLiveScoreBase/incidents/soccer/${Uri.encodeComponent(matchId)}?locale=en',
      );
      final res = await http.get(
        uri,
        headers: const {'Accept': 'application/json', 'User-Agent': 'Mozilla/5.0'},
      ).timeout(const Duration(seconds: 7));
      if (res.statusCode != 200) return null;
      final decoded = jsonDecode(utf8.decode(res.bodyBytes));
      if (decoded is! Map || decoded['Incs'] is! Map) return const [];
      final incsMap = decoded['Incs'] as Map;
      final keys = incsMap.keys.map((k) => k.toString()).toList()
        ..sort((a, b) => (int.tryParse(a) ?? 0).compareTo(int.tryParse(b) ?? 0));
      final out = <RatibaIncident>[];

      String? mapType(dynamic code) {
        switch (code) {
          case 36:
            return 'goal';
          case 37:
            return 'penalty';
          case 39:
            return 'own_goal';
          case 38:
          case 40:
            return 'missed_penalty';
          case 43:
            return 'yellow';
          case 44:
          case 45:
            return 'red';
          default:
            return null;
        }
      }

      String playerName(Map m) {
        final pn = (m['Pn'] ?? '').toString().trim();
        if (pn.isNotEmpty) return pn;
        return '${m['Fn'] ?? ''} ${m['Ln'] ?? ''}'.trim();
      }

      String fmtMin(Map m) {
        final min = m['Min'];
        if (min is! num) return '';
        final ex = m['MinEx'];
        if (ex is num && ex > 0) return '${min.toInt()}+${ex.toInt()}\'';
        return '${min.toInt()}\'';
      }

      for (final k in keys) {
        final bucket = incsMap[k];
        if (bucket is! List) continue;
        for (final item in bucket.whereType<Map>()) {
          final side = item['Nm'] == 2 ? 'away' : 'home';
          final sc = item['Sc'];
          final scoreAfter = sc is List && sc.length == 2 ? '${sc[0]} - ${sc[1]}' : '';
          final nested = item['Incs'];
          if (nested is List && nested.isNotEmpty && nested.first is Map) {
            final primary = nested.first as Map;
            final assist = nested.length > 1 && nested[1] is Map ? nested[1] as Map : null;
            final type = mapType(primary['IT'] ?? item['IT']);
            if (type == null) continue;
            out.add(RatibaIncident(
              minute: fmtMin(primary),
              teamSide: side,
              type: type,
              playerName: playerName(primary),
              assistName: assist != null ? playerName(assist) : '',
              scoreAfter: scoreAfter,
            ));
          } else {
            final type = mapType(item['IT']);
            if (type == null) continue;
            out.add(RatibaIncident(
              minute: fmtMin(item),
              teamSide: side,
              type: type,
              playerName: playerName(item),
              assistName: '',
              scoreAfter: scoreAfter,
            ));
          }
        }
      }
      return out;
    } catch (_) {
      return null;
    }
  }

  List<RatibaMatch> _parseDirectStages(List stages) {
    final out = <RatibaMatch>[];
    for (final st in stages.whereType<Map>()) {
      final leagueId = (st['Sid'] ?? '').toString();
      final cnm = (st['Cnm'] ?? '').toString().trim();
      final ccd = (st['Ccd'] ?? '').toString().trim().toLowerCase();
      final rawName = (st['CompN'] ?? st['Snm'] ?? 'League').toString().trim();
      final scd = (st['Scd'] ?? '').toString().trim().toLowerCase();

      final isTz = ccd == 'tanzania' ||
          cnm.toLowerCase().contains('tanzania') ||
          rawName.toLowerCase().contains('ligi kuu');
      final prio = _directPriority(ccd, cnm, rawName, scd, isTz);
      final leagueName = isTz && rawName.toLowerCase() == 'premier league'
          ? 'NBC Premier League (Ligi Kuu)'
          : rawName;
      final rawBadge = (st['badgeUrl'] ?? '').toString().trim();
      final badgeUrl = rawBadge.isEmpty
          ? ''
          : (rawBadge.startsWith('http') ? rawBadge : '$_kCompBadgeBase$rawBadge');
      final cleanCcd = ccd.replaceAll(RegExp(r'[^a-z0-9\-_]'), '');
      final flagUrl = cleanCcd.isEmpty ? '' : '$_kFlagBase$cleanCcd.png';

      final events = st['Events'];
      if (events is! List) continue;
      for (final ev in events.whereType<Map>()) {
        final eid = (ev['Eid'] ?? '').toString().trim();
        if (eid.isEmpty) continue;
        final esd = (ev['Esd'] ?? '').toString().replaceAll(RegExp(r'\D'), '');
        var dateKey = formatRatibaDateKey(todayEatDate());
        var kickoff = '--:--';
        var epochMs = DateTime.now().millisecondsSinceEpoch;
        if (esd.length >= 12) {
          final y = int.parse(esd.substring(0, 4));
          final mo = int.parse(esd.substring(4, 6));
          final d = int.parse(esd.substring(6, 8));
          final hh = int.parse(esd.substring(8, 10));
          final mm = int.parse(esd.substring(10, 12));
          dateKey = '${esd.substring(0, 4)}-${esd.substring(4, 6)}-${esd.substring(6, 8)}';
          kickoff = '${esd.substring(8, 10)}:${esd.substring(10, 12)}';
          epochMs = DateTime.utc(y, mo, d, hh - 3, mm).millisecondsSinceEpoch;
        }
        final esid = (ev['Esid'] as num?)?.toInt();
        final eps = (ev['Eps'] ?? '').toString().trim();
        final statusInfo = _classifyDirectStatus(esid, eps);

        RatibaTeam parseT(dynamic rawList) {
          final t = rawList is List && rawList.isNotEmpty && rawList.first is Map
              ? rawList.first as Map
              : const {};
          final nm = (t['Nm'] ?? 'Timu').toString().trim();
          final abr = (t['Abr'] ?? '').toString().trim();
          final img = (t['Img'] ?? '').toString().trim();
          final fc = (t['Fc'] ?? '').toString().trim().replaceFirst('#', '');
          return RatibaTeam(
            id: (t['ID'] ?? '').toString(),
            name: nm.isEmpty ? 'Timu' : nm,
            shortName: abr.isNotEmpty
                ? abr.toUpperCase()
                : (nm.length >= 3 ? nm.substring(0, 3) : nm).toUpperCase(),
            logoUrl: img.isEmpty
                ? ''
                : (img.startsWith('http') ? img : '$_kTeamIconBase$img'),
            colorHex: RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(fc)
                ? '#${fc.toUpperCase()}'
                : '#38BDF8',
          );
        }

        int? asInt(dynamic v) => v is num ? v.toInt() : int.tryParse('${v ?? ''}');

        out.add(RatibaMatch(
          id: eid,
          leagueId: leagueId.isEmpty ? '$ccd:$scd' : leagueId,
          leagueName: leagueName,
          countryName: cnm.isEmpty ? (isTz ? 'Tanzania' : 'World') : cnm,
          countryCode: ccd,
          leagueBadgeUrl: badgeUrl,
          countryFlagUrl: flagUrl,
          isTanzania: isTz,
          priority: prio,
          dateKey: dateKey,
          kickoffTime: kickoff,
          startEpochMs: epochMs,
          status: statusInfo.$1,
          statusText: statusInfo.$2,
          homeTeam: parseT(ev['T1']),
          awayTeam: parseT(ev['T2']),
          homeScore: asInt(ev['Tr1']),
          awayScore: asInt(ev['Tr2']),
          halfTimeHome: asInt(ev['Trh1']),
          halfTimeAway: asInt(ev['Trh2']),
        ));
      }
    }
    return out;
  }

  int _directPriority(String ccd, String cnm, String snm, String scd, bool isTz) {
    if (isTz) return 1;
    final l = snm.toLowerCase();
    final c = cnm.toLowerCase();
    if (l.contains('caf champions') ||
        l.contains('caf confederation') ||
        l.contains('africa cup') ||
        l.contains('afcon') ||
        l.contains('cecafa')) {
      return 2;
    }
    if (ccd == 'kenya' || ccd == 'uganda' || ccd == 'rwanda') return 3;
    if ((ccd == 'england' && (scd == 'premier-league' || l == 'premier league')) ||
        (l.contains('champions league') && (c.contains('uefa') || ccd.contains('champions')))) {
      return 3;
    }
    if ((ccd == 'spain' && l.contains('laliga')) ||
        (ccd == 'italy' && scd == 'serie-a') ||
        (ccd == 'germany' && scd == 'bundesliga') ||
        (ccd == 'france' && scd == 'ligue-1')) {
      return 4;
    }
    if (l.contains('europa league') ||
        l.contains('conference league') ||
        l.contains('fa cup') ||
        l.contains('world cup')) {
      return 5;
    }
    return 20;
  }

  (String, String) _classifyDirectStatus(int? esid, String eps) {
    final u = eps.toUpperCase();
    if (u == 'PST' ||
        u == 'POSTP.' ||
        u == 'CANC.' ||
        u == 'CANC' ||
        u == 'ABD' ||
        u == 'SUSP.' ||
        esid == 9 ||
        esid == 12 ||
        esid == 13 ||
        esid == 14) {
      return ('postponed', eps.isEmpty ? 'PST' : eps);
    }
    if (u == 'FT' ||
        u == 'AET' ||
        u == 'AP' ||
        u == 'AWD' ||
        esid == 6 ||
        esid == 7 ||
        esid == 8 ||
        esid == 15) {
      return ('finished', eps.isEmpty ? 'FT' : eps);
    }
    if (eps.contains("'") ||
        u == 'HT' ||
        u == 'ET' ||
        u == 'PEN' ||
        u == 'LIVE' ||
        esid == 2 ||
        esid == 3 ||
        esid == 4 ||
        esid == 5 ||
        esid == 10 ||
        esid == 11) {
      return ('live', eps.isEmpty ? 'LIVE' : eps);
    }
    return ('upcoming', eps.isEmpty ? 'NS' : eps);
  }

  List<RatibaLeagueGroup> _groupDirectMatches(List<RatibaMatch> matches) {
    final map = <String, List<RatibaMatch>>{};
    for (final m in matches) {
      final k = '${m.countryCode}::${m.leagueName.toLowerCase()}';
      map.putIfAbsent(k, () => <RatibaMatch>[]).add(m);
    }
    final groups = <RatibaLeagueGroup>[];
    for (final list in map.values) {
      list.sort((a, b) {
        int rank(RatibaMatch m) => m.isLive ? 0 : m.isUpcoming ? 1 : m.isFinished ? 2 : 3;
        final d = rank(a) - rank(b);
        return d != 0 ? d : a.startEpochMs.compareTo(b.startEpochMs);
      });
      final first = list.first;
      groups.add(RatibaLeagueGroup(
        id: first.leagueId,
        name: first.leagueName,
        countryName: first.countryName,
        countryCode: first.countryCode,
        badgeUrl: first.leagueBadgeUrl,
        flagUrl: first.countryFlagUrl,
        isTanzania: first.isTanzania,
        priority: first.priority,
        liveCount: list.where((m) => m.isLive).length,
        matches: list,
      ));
    }
    groups.sort((a, b) {
      if (a.isTanzania != b.isTanzania) return a.isTanzania ? -1 : 1;
      if (a.priority != b.priority) return a.priority - b.priority;
      if ((a.liveCount > 0) != (b.liveCount > 0)) return a.liveCount > 0 ? -1 : 1;
      return a.name.compareTo(b.name);
    });
    return groups;
  }
}
