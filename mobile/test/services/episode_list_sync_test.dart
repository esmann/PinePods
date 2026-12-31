// Keeping the order and filter of podcast pages the same on an account's devices.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pinepods_mobile/services/episode_list_sync.dart';
import 'package:pinepods_mobile/services/pinepods/pinepods_service.dart';
import 'package:pinepods_mobile/ui/pinepods/episode_list_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _url = 'https://example.com/feed';

/// The server's side for one account, with the same rules as rust-api.
class _Server {
  bool old = false;
  bool offline = false;
  final Map<String, String?> choices = {};
  final Set<int> refused = {};
  final List<String> calls = [];

  /// Runs while a request is being answered.
  Future<void> Function(http.Request)? during;

  Map<String, dynamic> get _all => {
        'default_sort': choices['null:sort'],
        'default_filter': choices['null:filter'],
        'podcasts': [
          for (final id in {
            for (final e in choices.entries)
              if (!e.key.startsWith('null') && e.value != null) int.parse(e.key.split(':').first)
          })
            {'podcast_id': id, 'sort': choices['$id:sort'], 'filter': choices['$id:filter']},
        ],
      };

  Future<http.Response> handle(http.Request request) async {
    calls.add('${request.method} ${request.url.pathSegments.last}');
    if (offline) throw http.ClientException('offline');
    if (old) return http.Response('', 404);
    if (request.method == 'PUT') {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      if (refused.contains(body['podcast_id'])) return http.Response('{}', 403);
      choices['${body['podcast_id']}:${body['field']}'] = body['value'] as String?;
    } else if (request.method == 'POST') {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      void fill(Object? id, String field, Object? value) => choices['$id:$field'] ??= value as String?;
      fill(null, 'sort', body['default_sort']);
      fill(null, 'filter', body['default_filter']);
      for (final p in body['podcasts'] as List) {
        fill(p['podcast_id'], 'sort', p['sort']);
        fill(p['podcast_id'], 'filter', p['filter']);
      }
    }
    final answer = http.Response(jsonEncode(_all), 200);
    await during?.call(request);
    return answer;
  }
}

void main() {
  late _Server server;
  late EpisodeListSync sync;

  Future<EpisodeListPreferences> device(Map<String, Object> stored) {
    SharedPreferences.setMockInitialValues(stored);
    sync = EpisodeListSync(service: PinepodsService(client: MockClient((r) => server.handle(r))));
    return EpisodeListPreferences.load();
  }

  Future<void> signIn({String host = 'https://pods.example.com', int user = 3}) =>
      sync.syncAccount(host, 'key-1', user);

  setUp(() => server = _Server());
  tearDown(() => EpisodeListPreferences.onChanged = null);

  test("a new device takes over the account's choices", () async {
    server.choices.addAll({'null:sort': 'oldest', 'null:filter': 'in_progress', '5:sort': 'title_az'});
    final prefs = await device({});
    await signIn();
    expect(prefs.defaultSort, EpisodeSortDirection.oldestFirst);
    expect(prefs.defaultFilter, PodcastPageFilter.inProgress);
    expect(prefs.sortFor(5, _url), EpisodeSortDirection.titleAZ);
    expect(prefs.sortFor(6, _url), EpisodeSortDirection.oldestFirst);
    expect(sync.updates.value, 1);
    await sync.sync();
    expect(sync.updates.value, 1, reason: 'nothing new');
  });

  test('choices from before syncing go to the account once, without replacing any', () async {
    server.choices['5:sort'] = 'longest';
    final prefs = await device({
      'default_episode_sort': 'oldest',
      'episode_sort_id_5': 'shortest',
      'episode_filter_id_5': 'inProgress',
      'episode_sort_id_6': 'not-a-sort',
    });
    await signIn();
    expect(server.choices['null:sort'], 'oldest');
    expect(server.choices['5:sort'], 'longest');
    expect(server.choices['5:filter'], 'in_progress');
    expect(prefs.sortFor(5, _url), EpisodeSortDirection.longestFirst);

    // Changed on another device: this one follows.
    server.choices.addAll({'null:sort': 'newest', '5:sort': null});
    await sync.sync();
    expect(prefs.sortFor(5, _url), EpisodeSortDirection.newestFirst);
    expect(server.calls.where((c) => c == 'POST import'), hasLength(1));
  });

  test('a change is sent at once, and choosing the default clears it', () async {
    final prefs = await device({});
    await signIn();
    await prefs.setDefaultSort(EpisodeSortDirection.oldestFirst);
    await prefs.setSortFor(5, _url, EpisodeSortDirection.longestFirst);
    await sync.sync();
    expect(server.choices, containsPair('null:sort', 'oldest'));
    expect(server.choices, containsPair('5:sort', 'longest'));
    await prefs.setSortFor(5, _url, EpisodeSortDirection.oldestFirst);
    await sync.sync();
    expect(server.choices['5:sort'], isNull);
    expect(prefs.unsent, isEmpty);
  });

  test('a change made offline is kept and sent later', () async {
    server.choices['null:sort'] = 'longest';
    final prefs = await device({});
    await signIn();
    server.offline = true;
    await prefs.setDefaultSort(EpisodeSortDirection.oldestFirst);
    await sync.sync();
    expect(prefs.defaultSort, EpisodeSortDirection.oldestFirst);
    expect(server.choices['null:sort'], 'longest');
    server.offline = false;
    await sync.sync();
    expect(server.choices['null:sort'], 'oldest');
    expect(prefs.defaultSort, EpisodeSortDirection.oldestFirst);
  });

  test('a change made while syncing is not undone', () async {
    final prefs = await device({});
    await signIn();
    var once = true;
    server.during = (request) async {
      if (request.method != 'GET' || !once) return;
      once = false;
      await prefs.setDefaultSort(EpisodeSortDirection.titleZA);
    };
    await sync.sync();
    await sync.sync();
    expect(prefs.defaultSort, EpisodeSortDirection.titleZA);
    expect(server.choices['null:sort'], 'title_za');
  });

  test('an older server leaves it a device setting until it is updated', () async {
    server.old = true;
    final prefs = await device({});
    await signIn();
    await prefs.setDefaultSort(EpisodeSortDirection.oldestFirst);
    await sync.sync();
    expect(prefs.defaultSort, EpisodeSortDirection.oldestFirst);
    server.old = false;
    await sync.sync();
    expect(server.choices['null:sort'], 'oldest');
  });

  test('a refused podcast does not hold up the rest', () async {
    final prefs = await device({});
    await signIn();
    server.refused.add(5);
    await prefs.setSortFor(5, _url, EpisodeSortDirection.longestFirst);
    await prefs.setDefaultFilter(PodcastPageFilter.unplayed);
    await sync.sync();
    expect(server.choices['null:filter'], 'unplayed');
    expect(prefs.unsent, isEmpty);
  });

  test("another account doesn't get these choices", () async {
    final prefs = await device({'default_episode_sort': 'oldest', 'episode_sort_id_5': 'longest'});
    await signIn();
    await sync.syncAccount(null, null, null);
    expect(prefs.defaultSort, EpisodeSortDirection.oldestFirst, reason: 'the same account may come back');
    server = _Server();
    await signIn(host: 'https://other.example.com');
    expect(server.choices.values.nonNulls, isEmpty);
    expect(prefs.sortFor(5, _url), EpisodeSortDirection.newestFirst);
  });

  test('a choice made before following goes to the podcast', () async {
    final prefs = await device({});
    await signIn();
    await prefs.setSortFor(0, _url, EpisodeSortDirection.shortestFirst);
    await prefs.setFilterFor(0, _url, PodcastPageFilter.played);
    expect(prefs.unsent, isEmpty);
    await prefs.adopt(5, _url);
    await sync.sync();
    expect(server.choices, {
      'null:sort': null,
      'null:filter': null,
      '5:sort': 'shortest',
      '5:filter': 'played',
    });
    expect(prefs.sortFor(5, 'https://example.com/moved'), EpisodeSortDirection.shortestFirst);
  });
}
