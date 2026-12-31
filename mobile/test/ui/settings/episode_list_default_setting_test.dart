// The default episode order and filter for podcast pages, and a podcast's own choice over it.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pinepods_mobile/l10n/app_localizations.dart';
import 'package:pinepods_mobile/ui/pinepods/episode_list_preferences.dart';
import 'package:pinepods_mobile/ui/settings/episode_list_default_setting.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const url = 'https://example.com/feed';

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('starts with every episode, newest first', () async {
    final prefs = await EpisodeListPreferences.load();
    expect(prefs.sortFor(1, url), EpisodeSortDirection.newestFirst);
    expect(prefs.filterFor(1, url), PodcastPageFilter.all);
  });

  test("a podcast's own choice wins over the default", () async {
    final prefs = await EpisodeListPreferences.load();
    await prefs.setSortFor(1, url, EpisodeSortDirection.longestFirst);
    await prefs.setFilterFor(1, url, PodcastPageFilter.played);
    await prefs.setDefaultSort(EpisodeSortDirection.oldestFirst);
    await prefs.setDefaultFilter(PodcastPageFilter.unplayed);

    expect(prefs.sortFor(1, url), EpisodeSortDirection.longestFirst);
    expect(prefs.filterFor(1, url), PodcastPageFilter.played);
    expect(prefs.sortFor(2, 'other'), EpisodeSortDirection.oldestFirst);
    expect(prefs.filterFor(2, 'other'), PodcastPageFilter.unplayed);
  });

  test('newest first and all can be chosen over another default', () async {
    final prefs = await EpisodeListPreferences.load();
    await prefs.setDefaultSort(EpisodeSortDirection.oldestFirst);
    await prefs.setDefaultFilter(PodcastPageFilter.unplayed);
    await prefs.setSortFor(1, url, EpisodeSortDirection.newestFirst);
    await prefs.setFilterFor(1, url, PodcastPageFilter.all);

    expect(prefs.sortFor(1, url), EpisodeSortDirection.newestFirst);
    expect(prefs.filterFor(1, url), PodcastPageFilter.all);
  });

  test('choosing the default makes a podcast follow it again', () async {
    // Saved by an earlier version, under the feed URL.
    SharedPreferences.setMockInitialValues({'episode_sort_${url.hashCode}': 'title_az'});
    final prefs = await EpisodeListPreferences.load();
    expect(prefs.sortFor(1, url), EpisodeSortDirection.titleAZ);

    await prefs.setSortFor(1, url, EpisodeSortDirection.newestFirst);
    await prefs.setDefaultSort(EpisodeSortDirection.shortestFirst);
    expect(prefs.sortFor(1, url), EpisodeSortDirection.shortestFirst);
  });

  test('hidden is not remembered', () async {
    final prefs = await EpisodeListPreferences.load();
    await prefs.setFilterFor(1, url, PodcastPageFilter.played);
    await prefs.setFilterFor(1, url, PodcastPageFilter.hidden);
    expect(prefs.filterFor(1, url), PodcastPageFilter.played);
  });

  testWidgets('the settings store what is picked', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: EpisodeListDefaultSetting()),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Newest first'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Oldest first').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('All'));
    await tester.pumpAndSettle();
    expect(find.text('Hidden'), findsNothing);
    await tester.tap(find.text('Unplayed').last);
    await tester.pumpAndSettle();

    final prefs = await EpisodeListPreferences.load();
    expect(prefs.defaultSort, EpisodeSortDirection.oldestFirst);
    expect(prefs.defaultFilter, PodcastPageFilter.unplayed);
    expect(find.text('Oldest first'), findsOneWidget);
    expect(find.text('Unplayed'), findsOneWidget);
  });
}
