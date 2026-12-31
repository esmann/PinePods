import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pinepods_mobile/bloc/settings/settings_bloc.dart';
import 'package:pinepods_mobile/services/settings/mobile_settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('the episode date style defaults to relative and is saved', () async {
    WidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final service = (await MobileSettingsService.instance())!;
    final bloc = SettingsBloc(service);
    expect(bloc.currentSettings.episodeDateStyle, 'relative');

    bloc.setEpisodeDateStyle('auto');
    await pumpEventQueue();

    expect(bloc.currentSettings.episodeDateStyle, 'auto');
    expect(SettingsBloc(service).currentSettings.episodeDateStyle, 'auto');
  });
}
