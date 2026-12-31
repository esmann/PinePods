// How a podcast's page sorts and filters its episodes: a default for every podcast, and the choice
// made on a podcast's own page, which wins over it. Both are kept on this device.
import 'package:flutter/widgets.dart';
import 'package:pinepods_mobile/l10n/L.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Sort direction for episodes within a podcast
enum EpisodeSortDirection {
  newestFirst('newest'),
  oldestFirst('oldest'),
  shortestFirst('shortest'),
  longestFirst('longest'),
  titleAZ('title_az'),
  titleZA('title_za');

  /// How it is stored.
  final String key;

  const EpisodeSortDirection(this.key);

  static EpisodeSortDirection? fromKey(String? key) => values.where((s) => s.key == key).firstOrNull;

  String label(BuildContext context) => switch (this) {
        newestFirst => L.of(context)!.sort_newest_first,
        oldestFirst => L.of(context)!.sort_oldest_first,
        shortestFirst => L.of(context)!.sort_shortest_first,
        longestFirst => L.of(context)!.sort_longest_first,
        titleAZ => L.of(context)!.sort_title_az,
        titleZA => L.of(context)!.sort_title_za,
      };
}

enum PodcastPageFilter {
  all,
  unplayed,
  inProgress,
  played,
  hidden;

  /// The filters a page can open on. Opening it on the hidden episodes would look like the others
  /// are gone.
  static const remembered = [all, unplayed, inProgress, played];

  static PodcastPageFilter? fromKey(String? key) => remembered.where((f) => f.name == key).firstOrNull;

  String label(BuildContext context) => switch (this) {
        all => L.of(context)!.filter_all,
        unplayed => L.of(context)!.episode_filter_unplayed_label,
        inProgress => L.of(context)!.filter_in_progress,
        played => L.of(context)!.episode_filter_played_label,
        hidden => L.of(context)!.filter_hidden,
      };
}

class EpisodeListPreferences {
  static const _defaultSortKey = 'default_episode_sort';
  static const _defaultFilterKey = 'default_episode_filter';

  final SharedPreferences _prefs;

  const EpisodeListPreferences(this._prefs);

  static Future<EpisodeListPreferences> load() async =>
      EpisodeListPreferences(await SharedPreferences.getInstance());

  EpisodeSortDirection get defaultSort =>
      EpisodeSortDirection.fromKey(_prefs.getString(_defaultSortKey)) ?? EpisodeSortDirection.newestFirst;

  PodcastPageFilter get defaultFilter =>
      PodcastPageFilter.fromKey(_prefs.getString(_defaultFilterKey)) ?? PodcastPageFilter.all;

  Future<void> setDefaultSort(EpisodeSortDirection sort) => _prefs.setString(_defaultSortKey, sort.key);

  Future<void> setDefaultFilter(PodcastPageFilter filter) => _prefs.setString(_defaultFilterKey, filter.name);

  /// Per-podcast preference key: the podcast id when known, as the feed URL can
  /// differ between the screens that open the page; else the URL.
  static String _podcastKey(String kind, int id, String url) => id > 0 ? '${kind}_id_$id' : _urlKey(kind, url);

  static String _urlKey(String kind, String url) => '${kind}_${url.hashCode}';

  EpisodeSortDirection sortFor(int id, String url) =>
      EpisodeSortDirection.fromKey(_prefs.getString(_podcastKey('episode_sort', id, url)) ??
          _prefs.getString(_urlKey('episode_sort', url))) ??
      defaultSort;

  PodcastPageFilter filterFor(int id, String url) =>
      PodcastPageFilter.fromKey(_prefs.getString(_podcastKey('episode_filter', id, url))) ?? defaultFilter;

  /// Remember the choice for one podcast. Choosing the default makes the podcast follow it again.
  Future<void> setSortFor(int id, String url, EpisodeSortDirection sort) async {
    if (sort == defaultSort) {
      await _prefs.remove(_podcastKey('episode_sort', id, url));
      await _prefs.remove(_urlKey('episode_sort', url));
    } else {
      await _prefs.setString(_podcastKey('episode_sort', id, url), sort.key);
    }
  }

  /// As [setSortFor]. Hidden is never remembered.
  Future<void> setFilterFor(int id, String url, PodcastPageFilter filter) async {
    if (filter == PodcastPageFilter.hidden) return;
    final key = _podcastKey('episode_filter', id, url);
    if (filter == defaultFilter) {
      await _prefs.remove(key);
    } else {
      await _prefs.setString(key, filter.name);
    }
  }
}
