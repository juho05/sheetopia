/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:flutter_system_integration/flutter_system_integration.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';
import 'package:sheetopia/data/repositories/importexport/importexport_repository.dart';
import 'package:sheetopia/data/repositories/keyvalue/key_value_repository.dart';
import 'package:sheetopia/data/repositories/logger/log_repository.dart';
import 'package:sheetopia/data/repositories/midi/midi_repository.dart';
import 'package:sheetopia/data/repositories/practice/practice_repository.dart';
import 'package:sheetopia/data/repositories/scores/score_processing_repository.dart';
import 'package:sheetopia/data/repositories/scores/scores_repository.dart';
import 'package:sheetopia/data/repositories/setlists/setlists_repository.dart';
import 'package:sheetopia/data/repositories/settings/settings_repository.dart';
import 'package:sheetopia/data/repositories/sync/sync_repository.dart';
import 'package:sheetopia/data/repositories/themeManager/theme_manager.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/pdf_validation_service.dart';
import 'package:sheetopia/data/services/score_processing/score_processing_service.dart';
import 'package:sheetopia/data/services/sync/sync_service.dart';
import 'package:sheetopia/data/services/thumbnail_service.dart';
import 'package:sheetopia/system_integration.dart';

Future<List<SingleChildWidget>> createProviders({
  required LogRepository logRepository,
}) async {
  final database = Database();
  await database.open();

  await logRepository.enablePersistence(database);

  final KeyValueRepository keyValue = KeyValueRepository(database: database);
  final SettingsRepository settings = SettingsRepository(
    keyValueRepository: keyValue,
  );
  await settings.load();

  final autoUpdatesSupported = AutoUpdateRepository.autoUpdatesSupported(
    systemIntegrationConfig,
  );

  return [
    Provider.value(value: database),
    Provider.value(value: logRepository),
    Provider.value(value: keyValue),
    Provider.value(value: settings),
    Provider(
      create: (context) => GitHubService(config: systemIntegrationConfig),
    ),
    Provider(
      create: (context) => VersionRepository(
        config: systemIntegrationConfig,
        github: context.read(),
        keyValue: keyValue,
      ),
    ),
    ChangeNotifierProvider(
      create: (context) => VersionCheckerViewModel(
        keyValue: keyValue,
        versionRepo: context.read(),
        settings: settings.versionChecking,
      )..check(),
    ),
    ChangeNotifierProvider(
      create: (context) => ThemeManager(
        keyValue: context.read(),
        appearanceSettings: context
            .read<SettingsRepository>()
            .appearanceSettings,
      ),
    ),
    Provider(create: (context) => ThumbnailService()),
    Provider(create: (context) => const PdfValidationService()),
    Provider(create: (context) => SyncService()),
    Provider(
      create: (context) => ScoresRepository(
        db: context.read(),
        thumbnailService: context.read(),
        pdfValidationService: context.read(),
      ),
    ),
    Provider(
      create: (context) =>
          SetlistsRepository(db: context.read(), scoresRepo: context.read()),
      lazy: false,
    ),
    Provider(
      create: (context) =>
          PracticeRepository(db: context.read(), scoresRepo: context.read()),
    ),
    Provider(
      create: (context) => SyncRepository(
        scoresRepo: context.read(),
        setlistsRepo: context.read(),
        practiceRepo: context.read(),
        keyValue: context.read(),
        db: context.read(),
        syncService: context.read(),
        thumbnailService: context.read(),
      ),
      dispose: (context, repo) => repo.dispose(),
      // sync should start immediately
      lazy: false,
    ),
    Provider(
      create: (context) => ScoreProcessingRepository(
        db: context.read(),
        scoresRepo: context.read(),
        service: ScoreProcessingService(),
      ),
      dispose: (context, repo) => repo.dispose(),
      lazy: false,
    ),
    ChangeNotifierProvider(
      create: (context) => ImportExportRepository(
        scoresRepo: context.read(),
        setlistsRepo: context.read(),
        practiceRepo: context.read(),
        syncRepo: context.read(),
        thumbnailService: context.read(),
        db: context.read(),
      ),
    ),
    Provider(
      create: (context) => MidiRepository(keyValue: context.read()),
      lazy: false,
    ),
    if (AppImageRepository.isAppImage)
      Provider(
        create: (context) => AppImageRepository(
          config: systemIntegrationConfig,
          keyValue: keyValue,
        ),
      ),
    if (AppImageRepository.isAppImage)
      ChangeNotifierProvider(
        create: (context) =>
            IntegrateAppImageViewModel(appImageRepository: context.read())
              ..check(),
      ),
    Provider(
      create: (context) => UpgradeMessagesRepository(
        config: systemIntegrationConfig,
        keyValue: keyValue,
        github: autoUpdatesSupported ? context.read() : null,
      ),
    ),
    ChangeNotifierProvider(
      create: (context) =>
          UpgradeMessagesViewModel(repository: context.read())..check(),
    ),
    if (autoUpdatesSupported)
      ChangeNotifierProvider(
        create: (context) => AutoUpdateRepository(
          config: systemIntegrationConfig,
          versionRepository: context.read(),
          github: context.read(),
          upgradeMessagesRepository: context.read(),
        ),
      ),
  ];
}
