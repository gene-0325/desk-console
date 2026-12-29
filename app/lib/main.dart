import 'package:material_ui/material_ui.dart';

import 'package:desk_console/app.dart';
import 'package:desk_console/services/device_control_service.dart';
import 'package:desk_console/services/settings_storage.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final deviceControlService = DeviceControlService();
  await deviceControlService.applyConsoleMode();

  runApp(
    DeskConsoleApp(
      deviceControlService: deviceControlService,
      settingsStorage: DeviceSettingsStorage(),
    ),
  );
}
