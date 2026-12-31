// How a podcast's page sorts and filters its episodes: a default for every podcast, and the choice
// made on a podcast's own page, which wins over it. This is the device's copy, so pages open at once
// and offline; EpisodeListSync shares it with the account's other devices.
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

/// One choice: the order or the filter, of one podcast or (without an id) the default.
typedef EpisodeListChoice = ({int? podcastId, String field});

class EpisodeListPreferences {
  static const _defaultSortKey = 'default_episode_sort';
  static const _defaultFilterKey = 'default_episode_filter';
  static const _accountKey = 'episode_list_account';
  static const _importedKey = 'episode_list_imported';
  static const _unsentKey = 'episode_list_unsent';

  /// Told after each change made here, to send it to the account.
  static void Function()? onChanged;

  final SharedPreferences _prefs;

  const EpisodeListPreferences(this._prefs);

  static Future<EpisodeListPreferences> load() async =>
      EpisodeListPreferences(await SharedPreferences.getInstance());

  EpisodeSortDirection get defaultSort =>
      EpisodeSortDirection.fromKey(_prefs.getString(_defaultSortKey)) ?? EpisodeSortDirection.newestFirst;

  PodcastPageFilter get defaultFilter =>
      PodcastPageFilter.fromKey(_prefs.getString(_defaultFilterKey)) ?? PodcastPageFilter.all;

  Future<void> setDefaultSort(EpisodeSortDirection sort) async {
    await _prefs.setString(_defaultSortKey, sort.key);
    await _changed((podcastId: null, field: 'sort'));
  }

  Future<void> setDefaultFilter(PodcastPageFilter filter) async {
    await _prefs.setString(_defaultFilterKey, filter.name);
    await _changed((podcastId: null, field: 'filter'));
  }

  /// Per-podcast preference key: the podcast id when known, as the feed URL can
  /// differ between the screens that open the page; else the URL.
  static String _podcastKey(String kind, int id, String url) => id > 0 ? '${kind}_id_$id' : _urlKey(kind, url);

  static String _urlKey(String kind, String url) => '${kind}_${url.hashCode}';

  EpisodeSortDirection sortFor(int id, String url) =>
      EpisodeSortDirection.fromKey(
          _prefs.getString(_podcastKey('episode_sort', id, url)) ?? _prefs.getString(_urlKey('episode_sort', url))) ??
      defaultSort;

  PodcastPageFilter filterFor(int id, String url) =>
      PodcastPageFilter.fromKey(_prefs.getString(_podcastKey('episode_filter', id, url)) ??
          _prefs.getString(_urlKey('episode_filter', url))) ??
      defaultFilter;

  /// Remember the choice for one podcast. Choosing the default makes the podcast follow it again.
  Future<void> setSortFor(int id, String url, EpisodeSortDirection sort) =>
      _setFor('sort', id, url, sort == defaultSort ? null : sort.key);

  /// As [setSortFor]. Hidden is never remembered.
  Future<void> setFilterFor(int id, String url, PodcastPageFilter filter) async {
    if (filter == PodcastPageFilter.hidden) return;
    await _setFor('filter', id, url, filter == defaultFilter ? null : filter.name);
  }

  Future<void> _setFor(String field, int id, String url, String? value) async {
    await _prefs.remove(_urlKey('episode_$field', url));
    await _put(_podcastKey('episode_$field', id, url), value);
    if (id > 0) await _changed((podcastId: id, field: field));
  }

  /// Move what was chosen under the feed URL, before the podcast was followed or by an earlier
  /// version, to the podcast itself, which can be shared. A choice it already has stays.
  Future<void> adopt(int id, String url) async {
    if (id <= 0) return;
    for (final field in const ['sort', 'filter']) {
      final value = _prefs.getString(_urlKey('episode_$field', url));
      if (value == null) continue;
      await _prefs.remove(_urlKey('episode_$field', url));
      if (_prefs.containsKey('episode_${field}_id_$id')) continue;
      await _put('episode_${field}_id_$id', value);
      await _changed((podcastId: id, field: field));
    }
  }

  Future<void> _put(String key, String? value) =>
      value == null ? _prefs.remove(key) : _prefs.setString(key, value);

  Future<void> _changed(EpisodeListChoice choice) async {
    await _prefs.setStringList(_unsentKey, {..._unsentNames, _name(choice)}.toList());
    onChanged?.call();
  }

  // What follows is for EpisodeListSync.

  List<String> get _unsentNames => _prefs.getStringList(_unsentKey) ?? const [];

  static String _name(EpisodeListChoice choice) => '${choice.podcastId ?? 'default'}:${choice.field}';

  static String _key(EpisodeListChoice choice) => choice.podcastId == null
      ? 'default_episode_${choice.field}'
      : 'episode_${choice.field}_id_${choice.podcastId}';

  /// The changes the account doesn't have yet.
  List<EpisodeListChoice> get unsent => [
        for (final name in _unsentNames)
          if (name.split(':') case [final podcast, final field]) (podcastId: int.tryParse(podcast), field: field),
      ];

  Future<void> markSent(EpisodeListChoice choice) =>
      _prefs.setStringList(_unsentKey, [..._unsentNames.where((name) => name != _name(choice))]);

  Future<void> forgetUnsent() => _prefs.remove(_unsentKey);

  /// The server's name for a choice, or null when none was made.
  String? valueOf(EpisodeListChoice choice) => _toServer(_prefs.getString(_key(choice)));

  /// The server writes "in_progress"; every other name is the same.
  static String? _toServer(String? value) => value == PodcastPageFilter.inProgress.name ? 'in_progress' : value;

  static String? _fromServer(Object? value) =>
      value == 'in_progress' ? PodcastPageFilter.inProgress.name : value as String?;

  /// Whether the choices made on this device have been given to the account.
  bool get imported => _prefs.getBool(_importedKey) ?? false;

  Future<void> setImported() => _prefs.setBool(_importedKey, true);

  static final _podcastChoice = RegExp(r'^episode_(sort|filter)_id_(\d+)$');

  Iterable<EpisodeListChoice> get _podcastChoices => [
        for (final key in _prefs.getKeys())
          if (_podcastChoice.firstMatch(key) case final match?)
            (podcastId: int.parse(match.group(2)!), field: match.group(1)!),
      ];

  /// Everything chosen on this device, the way the server writes it.
  Map<String, dynamic> toServer() {
    // A value the server doesn't know would have it refuse all of them.
    String? known(EpisodeListChoice choice) {
      final stored = _prefs.getString(_key(choice));
      final ok = choice.field == 'sort'
          ? EpisodeSortDirection.fromKey(stored) != null
          : PodcastPageFilter.fromKey(stored) != null;
      return ok ? _toServer(stored) : null;
    }

    return {
      'default_sort': known((podcastId: null, field: 'sort')),
      'default_filter': known((podcastId: null, field: 'filter')),
      'podcasts': [
        for (final id in {for (final choice in _podcastChoices) choice.podcastId!})
          {
            'podcast_id': id,
            'sort': known((podcastId: id, field: 'sort')),
            'filter': known((podcastId: id, field: 'filter')),
          },
      ],
    };
  }

  /// Take over the account's choices, except where a change made here is still to be sent.
  /// Returns whether anything is different now.
  Future<bool> applyServer(Map<String, dynamic> account) async {
    final values = <EpisodeListChoice, String?>{
      for (final choice in _podcastChoices) choice: null,
      (podcastId: null, field: 'sort'): _fromServer(account['default_sort']),
      (podcastId: null, field: 'filter'): _fromServer(account['default_filter']),
    };
    for (final podcast in (account['podcasts'] as List? ?? const []).cast<Map<String, dynamic>>()) {
      for (final field in const ['sort', 'filter']) {
        values[(podcastId: podcast['podcast_id'] as int, field: field)] = _fromServer(podcast[field]);
      }
    }
    var different = false;
    for (final MapEntry(key: choice, :value) in values.entries) {
      // Read each time: the user can choose something while this is writing.
      if (_unsentNames.contains(_name(choice)) || _prefs.getString(_key(choice)) == value) continue;
      different = true;
      await _put(_key(choice), value);
    }
    return different;
  }

  /// Say whose choices these are. Another account's are dropped: its podcast ids mean other podcasts.
  Future<void> useAccount(String account) async {
    final previous = _prefs.getString(_accountKey);
    if (previous == account) return;
    if (previous != null) {
      final choices = RegExp(r'^(default_episode_(sort|filter)|episode_(sort|filter)_(id_)?\d+)$');
      for (final key in _prefs.getKeys().where(choices.hasMatch).toList()) {
        await _prefs.remove(key);
      }
      await forgetUnsent();
      await _prefs.remove(_importedKey);
    }
    await _prefs.setString(_accountKey, account);
  }
}
