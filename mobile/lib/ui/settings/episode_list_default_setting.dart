import 'package:flutter/material.dart';
import 'package:pinepods_mobile/l10n/L.dart';
import 'package:pinepods_mobile/services/episode_list_sync.dart';
import 'package:pinepods_mobile/ui/icons/phosphor_icons.dart';
import 'package:pinepods_mobile/ui/pinepods/episode_list_preferences.dart';

/// The order and filter podcast pages open with, unless one was chosen on the podcast's own page.
class EpisodeListDefaultSetting extends StatefulWidget {
  const EpisodeListDefaultSetting({super.key});

  @override
  State<EpisodeListDefaultSetting> createState() => _EpisodeListDefaultSettingState();
}

class _EpisodeListDefaultSettingState extends State<EpisodeListDefaultSetting> {
  EpisodeListPreferences? _preferences;

  @override
  void initState() {
    super.initState();
    EpisodeListSync.instance.updates.addListener(_onUpdate);
    EpisodeListPreferences.load().then((preferences) {
      if (mounted) setState(() => _preferences = preferences);
    });
  }

  @override
  void dispose() {
    EpisodeListSync.instance.updates.removeListener(_onUpdate);
    super.dispose();
  }

  /// Another device's choice arrived.
  void _onUpdate() => setState(() {});

  @override
  Widget build(BuildContext context) {
    final preferences = _preferences;
    if (preferences == null) return const SizedBox.shrink();
    final l = L.of(context)!;
    return Column(
      children: [
        _tile<EpisodeSortDirection>(
          icon: PhosphorIconsRegular.sortAscending,
          title: l.default_episode_sort,
          description: l.default_episode_sort_description,
          value: preferences.defaultSort,
          options: {for (final sort in EpisodeSortDirection.values) sort: sort.label(context)},
          onChanged: preferences.setDefaultSort,
        ),
        _tile<PodcastPageFilter>(
          icon: PhosphorIconsRegular.funnel,
          title: l.default_episode_filter,
          description: l.default_episode_filter_description,
          value: preferences.defaultFilter,
          options: {for (final filter in PodcastPageFilter.remembered) filter: filter.label(context)},
          onChanged: preferences.setDefaultFilter,
        ),
      ],
    );
  }

  /// The choices go below the text, as beside it a long one leaves no room for the description.
  Widget _tile<T>({
    required IconData icon,
    required String title,
    required String description,
    required T value,
    required Map<T, String> options,
    required Future<void> Function(T) onChanged,
  }) {
    return ListTile(
      leading: Icon(icon),
      title: Text(title),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(description),
          DropdownButton<T>(
            value: value,
            isExpanded: true,
            underline: Container(),
            items: [
              for (final MapEntry(:key, value: label) in options.entries)
                DropdownMenuItem(value: key, child: Text(label)),
            ],
            onChanged: (picked) {
              if (picked == null) return;
              onChanged(picked);
              setState(() {});
            },
          ),
        ],
      ),
    );
  }
}
