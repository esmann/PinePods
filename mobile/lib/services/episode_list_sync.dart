// Keeps how podcast pages sort and filter episodes the same on all of an account's devices.
// EpisodeListPreferences holds this device's copy and the changes still to be sent.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:pinepods_mobile/services/pinepods/pinepods_service.dart';
import 'package:pinepods_mobile/ui/pinepods/episode_list_preferences.dart';

class EpisodeListSync {
  EpisodeListSync({PinepodsService? service}) : _service = service ?? PinepodsService();

  static EpisodeListSync instance = EpisodeListSync();

  final _log = Logger('EpisodeListSync');
  final PinepodsService _service;

  /// Goes up when choices made elsewhere arrive.
  final ValueNotifier<int> updates = ValueNotifier(0);

  String? _credentials;
  String? _account;
  Future<void>? _running;
  bool _again = false;

  /// Follow who is signed in. Nulls when signed out.
  Future<void> syncAccount(String? server, String? apiKey, int? userId) async {
    final signedIn = server != null && server.isNotEmpty && apiKey != null && apiKey.isNotEmpty && userId != null;
    final credentials = signedIn ? '$server|$apiKey|$userId' : null;
    if (credentials == _credentials) return;
    _credentials = credentials;
    _account = signedIn ? '$server|$userId' : null;
    if (!signedIn) {
      EpisodeListPreferences.onChanged = null;
      return;
    }
    _service.setCredentials(server, apiKey);
    EpisodeListPreferences.onChanged = () => unawaited(sync());
    await sync();
  }

  /// Send this device's changes and take over the account's. Without an answer from the server
  /// everything stays as it is, for the next time.
  Future<void> sync() {
    if (_running != null) {
      _again = true;
      return _running!;
    }
    return _running = _run().whenComplete(() => _running = null);
  }

  Future<void> _run() async {
    do {
      _again = false;
      try {
        await _syncOnce();
      } catch (e) {
        _log.fine('Could not sync episode order and filter: $e');
      }
    } while (_again);
  }

  Future<void> _syncOnce() async {
    final account = _account;
    if (account == null) return;
    final credentials = _credentials;
    final preferences = await EpisodeListPreferences.load();
    await preferences.useAccount(account);

    if (!preferences.imported) {
      final known = await _service.importEpisodeListPreferences(preferences.toServer());
      if (credentials != _credentials) return;
      if (known == null) {
        // An older server: they stay on this device, and all go along once it is updated.
        await preferences.forgetUnsent();
        return;
      }
      await preferences.setImported();
    }

    for (final choice in preferences.unsent) {
      final value = preferences.valueOf(choice);
      await _service.setEpisodeListPreference(choice.field, value, podcastId: choice.podcastId);
      if (credentials != _credentials) return;
      // Changed again meanwhile: that is still to be sent.
      if (preferences.valueOf(choice) == value) await preferences.markSent(choice);
    }

    final latest = await _service.getEpisodeListPreferences();
    if (latest == null || credentials != _credentials) return;
    if (await preferences.applyServer(latest)) updates.value++;
  }
}
