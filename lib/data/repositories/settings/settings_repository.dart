/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:flutter_system_integration/flutter_system_integration.dart';
import 'package:sheetopia/data/repositories/keyvalue/key_value_repository.dart';
import 'package:sheetopia/data/repositories/logger/log.dart';
import 'package:sheetopia/data/repositories/settings/appearance.dart';
import 'package:sheetopia/data/repositories/settings/logging.dart';
import 'package:sheetopia/data/repositories/settings/page_crop.dart';
import 'package:sheetopia/data/repositories/settings/page_sheet.dart';
import 'package:sheetopia/data/repositories/settings/page_turning.dart';
import 'package:sheetopia/system_integration.dart';

class SettingsRepository {
  final LoggingSettings logging;
  final AppearanceSettings appearanceSettings;
  final PageTurningSettings pageTurning;
  final PageCropSettings pageCrop;
  final PageSheetSettings pageSheet;
  final VersionCheckingSettings versionChecking;

  SettingsRepository({required KeyValueRepository keyValueRepository})
    : logging = LoggingSettings(keyValueRepository: keyValueRepository),
      appearanceSettings = AppearanceSettings(
        keyValueRepository: keyValueRepository,
      ),
      pageTurning = PageTurningSettings(keyValueRepository: keyValueRepository),
      pageCrop = PageCropSettings(keyValueRepository: keyValueRepository),
      pageSheet = PageSheetSettings(keyValueRepository: keyValueRepository),
      versionChecking = VersionCheckingSettings(
        config: systemIntegrationConfig,
        keyValue: keyValueRepository,
      );

  Future<void> load() async {
    Log.debug("loading settings from db");
    await logging.load();
    await Future.wait([
      appearanceSettings.load(),
      pageTurning.load(),
      pageCrop.load(),
      pageSheet.load(),
      versionChecking.load(),
    ]);
  }

  void dispose() {
    appearanceSettings.dispose();
    pageTurning.dispose();
    pageCrop.dispose();
    pageSheet.dispose();
    versionChecking.dispose();
    logging.dispose();
  }
}
