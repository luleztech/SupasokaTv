import 'package:flutter/foundation.dart';

/// Quick-filter keys shown on the Radio tab.
abstract final class RadioFilterKey {
  static const all = 'all';
  static const favorites = 'favorites';
  static const music = 'music';
  static const news = 'news';
  static const sports = 'sports';
  static const gospel = 'gospel';
  static const talk = 'talk';
  static const education = 'education';
}

/// Human-friendly Swahili labels for radio-tanzania.com genre slugs.
const Map<String, String> kRadioGenreLabels = {
  'talk': 'Mazungumzo',
  'news': 'Habari',
  'sports': 'Michezo',
  'gospel': 'Injili',
  'christian': 'Kikristo',
  'religious': 'Dini',
  'pop': 'Pop & Burudani',
  'hits': 'Hits',
  'african-music': 'Muziki wa Afrika',
  'rb': 'R&B',
  'hip-hop': 'Hip-Hop',
  'top-40': 'Top 40',
  'adult-contemporary': 'Contemporary',
  'education': 'Elimu',
};

const Set<String> _kMusicGenres = {
  'pop',
  'hits',
  'african-music',
  'rb',
  'hip-hop',
  'top-40',
  'adult-contemporary',
};

const Set<String> _kGospelGenres = {
  'gospel',
  'christian',
  'religious',
};

String radioGenreLabel(String slug) {
  final key = slug.trim().toLowerCase();
  if (key.isEmpty) return '';
  return kRadioGenreLabels[key] ??
      '${key[0].toUpperCase()}${key.substring(1).replaceAll('-', ' ')}';
}

/// A Tanzanian live radio station sourced from https://radio-tanzania.com/.
/// All stations are 100% free to listen to without any subscription or payment.
@immutable
class RadioStation {
  const RadioStation({
    required this.id,
    required this.name,
    required this.streamUrl,
    this.streamId = '',
    this.logoUrl = '',
    this.city = 'Tanzania',
    this.frequency = '',
    this.meta = '',
    this.pageUrl = '',
    this.genres = const <String>[],
    this.rank = 9999,
  });

  final String id;
  final String streamId;
  final String name;
  final String streamUrl;
  final String logoUrl;
  final String city;
  final String frequency;
  final String meta;
  final String pageUrl;
  final List<String> genres;
  final int rank;

  String get displayCity => city.trim().isEmpty ? 'Tanzania' : city.trim();

  String get displaySubtitle {
    if (meta.trim().isNotEmpty) return meta.trim();
    if (frequency.trim().isNotEmpty) {
      return '$displayCity · ${frequency.trim()}';
    }
    return displayCity;
  }

  /// Primary genre badge text, if available.
  String? get primaryGenreLabel {
    if (genres.isEmpty) return null;
    return radioGenreLabel(genres.first);
  }

  /// Ordered, deduplicated stream URLs for reliable playback across platforms.
  ///
  /// Mirrors radio-tanzania.com's HTTPS relay (`https://a.tunzilla.com/<http_url>`)
  /// so plain HTTP Shoutcast/Icecast streams play reliably on both Web (avoiding
  /// mixed-content blocks) and mobile networks that block non-standard ports.
  List<String> playbackCandidates({bool? forWeb}) {
    final isWeb = forWeb ?? kIsWeb;
    final raw = streamUrl.trim();
    if (raw.isEmpty) return const <String>[];

    final isHttp = raw.toLowerCase().startsWith('http://');
    final tunzilla = isHttp ? 'https://a.tunzilla.com/$raw' : null;

    final out = <String>[];
    void addUnique(String? url) {
      if (url == null || url.isEmpty) return;
      if (!out.contains(url)) out.add(url);
    }

    if (isWeb) {
      addUnique(tunzilla);
      addUnique(raw);
    } else {
      addUnique(raw);
      addUnique(tunzilla);
      if (raw.endsWith('/;')) {
        addUnique(raw.substring(0, raw.length - 1));
      }
    }
    return out;
  }

  bool matchesFilter(String filterKey, {Set<String> favoriteIds = const {}}) {
    switch (filterKey) {
      case RadioFilterKey.all:
        return true;
      case RadioFilterKey.favorites:
        return favoriteIds.contains(id);
      case RadioFilterKey.music:
        return genres.any(_kMusicGenres.contains);
      case RadioFilterKey.news:
        return genres.contains('news');
      case RadioFilterKey.sports:
        return genres.contains('sports');
      case RadioFilterKey.gospel:
        return genres.any(_kGospelGenres.contains);
      case RadioFilterKey.talk:
        return genres.contains('talk');
      case RadioFilterKey.education:
        return genres.contains('education');
      default:
        return genres.contains(filterKey);
    }
  }

  bool matchesQuery(String rawQuery) {
    final q = rawQuery.trim().toLowerCase();
    if (q.isEmpty) return true;
    if (name.toLowerCase().contains(q)) return true;
    if (city.toLowerCase().contains(q)) return true;
    if (frequency.toLowerCase().contains(q)) return true;
    if (meta.toLowerCase().contains(q)) return true;
    for (final g in genres) {
      if (g.toLowerCase().contains(q) ||
          radioGenreLabel(g).toLowerCase().contains(q)) {
        return true;
      }
    }
    return false;
  }

  RadioStation copyWith({
    String? id,
    String? streamId,
    String? name,
    String? streamUrl,
    String? logoUrl,
    String? city,
    String? frequency,
    String? meta,
    String? pageUrl,
    List<String>? genres,
    int? rank,
  }) {
    return RadioStation(
      id: id ?? this.id,
      streamId: streamId ?? this.streamId,
      name: name ?? this.name,
      streamUrl: streamUrl ?? this.streamUrl,
      logoUrl: logoUrl ?? this.logoUrl,
      city: city ?? this.city,
      frequency: frequency ?? this.frequency,
      meta: meta ?? this.meta,
      pageUrl: pageUrl ?? this.pageUrl,
      genres: genres ?? this.genres,
      rank: rank ?? this.rank,
    );
  }

  factory RadioStation.fromJson(Map<String, dynamic> json) {
    final rawGenres = json['genres'];
    final genres = <String>[];
    if (rawGenres is List) {
      for (final g in rawGenres) {
        final s = g.toString().trim();
        if (s.isNotEmpty) genres.add(s);
      }
    } else if (rawGenres is String && rawGenres.trim().isNotEmpty) {
      genres.add(rawGenres.trim());
    }

    return RadioStation(
      id: json['id']?.toString().trim() ?? '',
      streamId: json['streamId']?.toString().trim() ?? '',
      name: json['name']?.toString().trim() ?? '',
      streamUrl: json['streamUrl']?.toString().trim() ?? '',
      logoUrl: json['logoUrl']?.toString().trim() ?? '',
      city: json['city']?.toString().trim().isNotEmpty == true
          ? json['city'].toString().trim()
          : 'Tanzania',
      frequency: json['frequency']?.toString().trim() ?? '',
      meta: json['meta']?.toString().trim() ?? '',
      pageUrl: json['pageUrl']?.toString().trim() ?? '',
      genres: genres,
      rank: (json['rank'] is num)
          ? (json['rank'] as num).toInt()
          : int.tryParse(json['rank']?.toString() ?? '') ?? 9999,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'streamId': streamId,
        'name': name,
        'streamUrl': streamUrl,
        'logoUrl': logoUrl,
        'city': city,
        'frequency': frequency,
        'meta': meta,
        'pageUrl': pageUrl,
        'genres': genres,
        'rank': rank,
      };
}

/// Live "now playing" track info returned by radio-tanzania.com or ICY metadata.
@immutable
class RadioTrackInfo {
  const RadioTrackInfo({
    required this.title,
    this.artist = '',
    this.artworkUrl = '',
  });

  final String title;
  final String artist;
  final String artworkUrl;

  String get displayLine {
    final t = title.trim();
    final a = artist.trim();
    if (a.isNotEmpty && t.isNotEmpty) return '$a — $t';
    return t.isNotEmpty ? t : a;
  }

  bool get isNotEmpty => title.trim().isNotEmpty || artist.trim().isNotEmpty;
}
