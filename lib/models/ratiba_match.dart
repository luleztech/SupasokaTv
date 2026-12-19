import 'package:flutter/material.dart';

class RatibaTeam {
  const RatibaTeam({
    required this.id,
    required this.name,
    required this.shortName,
    required this.logoUrl,
    required this.colorHex,
  });

  final String id;
  final String name;
  final String shortName;
  final String logoUrl;
  final String colorHex;

  Color get accentColor {
    final clean = colorHex.trim().replaceFirst('#', '');
    if (clean.length == 6) {
      final v = int.tryParse('FF$clean', radix: 16);
      if (v != null) return Color(v);
    }
    return const Color(0xFF38BDF8);
  }

  factory RatibaTeam.fromJson(Map<String, dynamic> j) {
    final name = (j['name'] ?? 'Timu').toString().trim();
    final shortName = (j['shortName'] ?? '').toString().trim();
    return RatibaTeam(
      id: (j['id'] ?? '').toString(),
      name: name.isEmpty ? 'Timu' : name,
      shortName: shortName.isNotEmpty
          ? shortName
          : (name.length >= 3 ? name.substring(0, 3) : name).toUpperCase(),
      logoUrl: (j['logoUrl'] ?? '').toString().trim(),
      colorHex: (j['colorHex'] ?? '#38BDF8').toString(),
    );
  }
}

class RatibaMatch {
  const RatibaMatch({
    required this.id,
    required this.leagueId,
    required this.leagueName,
    required this.countryName,
    required this.countryCode,
    required this.leagueBadgeUrl,
    required this.countryFlagUrl,
    required this.isTanzania,
    required this.priority,
    required this.dateKey,
    required this.kickoffTime,
    required this.startEpochMs,
    required this.status,
    required this.statusText,
    required this.homeTeam,
    required this.awayTeam,
    this.homeScore,
    this.awayScore,
    this.halfTimeHome,
    this.halfTimeAway,
  });

  final String id;
  final String leagueId;
  final String leagueName;
  final String countryName;
  final String countryCode;
  final String leagueBadgeUrl;
  final String countryFlagUrl;
  final bool isTanzania;
  final int priority;
  final String dateKey;
  final String kickoffTime;
  final int startEpochMs;
  final String status; // 'live' | 'upcoming' | 'finished' | 'postponed'
  final String statusText;
  final RatibaTeam homeTeam;
  final RatibaTeam awayTeam;
  final int? homeScore;
  final int? awayScore;
  final int? halfTimeHome;
  final int? halfTimeAway;

  bool get isLive => status == 'live';
  bool get isUpcoming => status == 'upcoming';
  bool get isFinished => status == 'finished';
  bool get isPostponed => status == 'postponed';

  bool get homeWinning =>
      homeScore != null && awayScore != null && homeScore! > awayScore!;
  bool get awayWinning =>
      homeScore != null && awayScore != null && awayScore! > homeScore!;

  bool matchesQuery(String raw) {
    final q = raw.trim().toLowerCase();
    if (q.isEmpty) return true;
    return homeTeam.name.toLowerCase().contains(q) ||
        awayTeam.name.toLowerCase().contains(q) ||
        leagueName.toLowerCase().contains(q) ||
        countryName.toLowerCase().contains(q);
  }

  factory RatibaMatch.fromJson(Map<String, dynamic> j) {
    int? asInt(dynamic v) => v is num ? v.toInt() : int.tryParse('${v ?? ''}');
    return RatibaMatch(
      id: (j['id'] ?? '').toString(),
      leagueId: (j['leagueId'] ?? '').toString(),
      leagueName: (j['leagueName'] ?? 'League').toString(),
      countryName: (j['countryName'] ?? '').toString(),
      countryCode: (j['countryCode'] ?? '').toString(),
      leagueBadgeUrl: (j['leagueBadgeUrl'] ?? '').toString().trim(),
      countryFlagUrl: (j['countryFlagUrl'] ?? '').toString().trim(),
      isTanzania: j['isTanzania'] == true,
      priority: asInt(j['priority']) ?? 20,
      dateKey: (j['dateKey'] ?? '').toString(),
      kickoffTime: (j['kickoffTime'] ?? '--:--').toString(),
      startEpochMs: asInt(j['startEpochMs']) ?? 0,
      status: (j['status'] ?? 'upcoming').toString(),
      statusText: (j['statusText'] ?? 'NS').toString(),
      homeTeam: RatibaTeam.fromJson(
        j['homeTeam'] is Map
            ? Map<String, dynamic>.from(j['homeTeam'] as Map)
            : const <String, dynamic>{},
      ),
      awayTeam: RatibaTeam.fromJson(
        j['awayTeam'] is Map
            ? Map<String, dynamic>.from(j['awayTeam'] as Map)
            : const <String, dynamic>{},
      ),
      homeScore: asInt(j['homeScore']),
      awayScore: asInt(j['awayScore']),
      halfTimeHome: asInt(j['halfTimeHome']),
      halfTimeAway: asInt(j['halfTimeAway']),
    );
  }
}

class RatibaLeagueGroup {
  const RatibaLeagueGroup({
    required this.id,
    required this.name,
    required this.countryName,
    required this.countryCode,
    required this.badgeUrl,
    required this.flagUrl,
    required this.isTanzania,
    required this.priority,
    required this.liveCount,
    required this.matches,
  });

  final String id;
  final String name;
  final String countryName;
  final String countryCode;
  final String badgeUrl;
  final String flagUrl;
  final bool isTanzania;
  final int priority;
  final int liveCount;
  final List<RatibaMatch> matches;

  factory RatibaLeagueGroup.fromJson(Map<String, dynamic> j) {
    final rawMatches = j['matches'];
    final matches = rawMatches is List
        ? rawMatches
            .whereType<Map>()
            .map((m) => RatibaMatch.fromJson(Map<String, dynamic>.from(m)))
            .toList(growable: false)
        : const <RatibaMatch>[];
    return RatibaLeagueGroup(
      id: (j['id'] ?? '').toString(),
      name: (j['name'] ?? 'League').toString(),
      countryName: (j['countryName'] ?? '').toString(),
      countryCode: (j['countryCode'] ?? '').toString(),
      badgeUrl: (j['badgeUrl'] ?? '').toString().trim(),
      flagUrl: (j['flagUrl'] ?? '').toString().trim(),
      isTanzania: j['isTanzania'] == true,
      priority: (j['priority'] as num?)?.toInt() ?? 20,
      liveCount: (j['liveCount'] as num?)?.toInt() ??
          matches.where((m) => m.isLive).length,
      matches: matches,
    );
  }
}

class RatibaIncident {
  const RatibaIncident({
    required this.minute,
    required this.teamSide,
    required this.type,
    required this.playerName,
    required this.assistName,
    required this.scoreAfter,
  });

  final String minute;
  final String teamSide; // 'home' | 'away'
  final String type; // 'goal' | 'penalty' | 'own_goal' | 'yellow' | 'red' | 'missed_penalty'
  final String playerName;
  final String assistName;
  final String scoreAfter;

  bool get isGoal => type == 'goal' || type == 'penalty' || type == 'own_goal';

  factory RatibaIncident.fromJson(Map<String, dynamic> j) {
    return RatibaIncident(
      minute: (j['minute'] ?? '').toString(),
      teamSide: (j['teamSide'] ?? 'home').toString(),
      type: (j['type'] ?? 'goal').toString(),
      playerName: (j['playerName'] ?? '').toString(),
      assistName: (j['assistName'] ?? '').toString(),
      scoreAfter: (j['scoreAfter'] ?? '').toString(),
    );
  }
}

class RatibaDayData {
  const RatibaDayData({
    required this.date,
    required this.serverNowMs,
    required this.liveCount,
    required this.totalMatches,
    required this.leagues,
    required this.tanzaniaUpcoming,
    required this.tanzaniaRecent,
  });

  final String date;
  final int serverNowMs;
  final int liveCount;
  final int totalMatches;
  final List<RatibaLeagueGroup> leagues;
  final List<RatibaMatch> tanzaniaUpcoming;
  final List<RatibaMatch> tanzaniaRecent;

  factory RatibaDayData.fromJson(Map<String, dynamic> j) {
    List<RatibaMatch> parseMatchList(dynamic raw) {
      if (raw is! List) return const <RatibaMatch>[];
      return raw
          .whereType<Map>()
          .map((m) => RatibaMatch.fromJson(Map<String, dynamic>.from(m)))
          .toList(growable: false);
    }

    final rawLeagues = j['leagues'];
    final leagues = rawLeagues is List
        ? rawLeagues
            .whereType<Map>()
            .map((g) => RatibaLeagueGroup.fromJson(Map<String, dynamic>.from(g)))
            .toList(growable: false)
        : const <RatibaLeagueGroup>[];

    return RatibaDayData(
      date: (j['date'] ?? '').toString(),
      serverNowMs: (j['serverNowMs'] as num?)?.toInt() ??
          DateTime.now().millisecondsSinceEpoch,
      liveCount: (j['liveCount'] as num?)?.toInt() ??
          leagues.fold<int>(0, (s, g) => s + g.liveCount),
      totalMatches: (j['totalMatches'] as num?)?.toInt() ??
          leagues.fold<int>(0, (s, g) => s + g.matches.length),
      leagues: leagues,
      tanzaniaUpcoming: parseMatchList(j['tanzaniaUpcoming']),
      tanzaniaRecent: parseMatchList(j['tanzaniaRecent']),
    );
  }
}
