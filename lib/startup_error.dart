/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:flutter_system_integration/flutter_system_integration.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/system_integration.dart';
import 'package:url_launcher/url_launcher.dart';

final AutoUpdateRepository? _autoUpdateRepository =
    AutoUpdateRepository.autoUpdatesSupported(systemIntegrationConfig)
    ? _createAutoUpdateRepository()
    : null;

AutoUpdateRepository _createAutoUpdateRepository() {
  final github = GitHubService(config: systemIntegrationConfig);
  return AutoUpdateRepository(
    config: systemIntegrationConfig,
    github: github,
    versionRepository: VersionRepository(
      config: systemIntegrationConfig,
      github: github,
      keyValue: _MemoryKeyValueStore(),
    ),
  );
}

class _MemoryKeyValueStore implements KeyValueStore {
  final Map<String, Object?> _values = {};

  @override
  Future<void> store<T>(String key, T value) async => _values[key] = value;

  @override
  Future<void> remove(String key) async => _values.remove(key);

  @override
  Future<String?> loadString(String key) async => _values[key] as String?;

  @override
  Future<bool?> loadBool(String key) async => _values[key] as bool?;

  @override
  Future<DateTime?> loadDateTime(String key) async => _values[key] as DateTime?;

  @override
  Future<T?> loadObject<T>(
    String key,
    T Function(Map<String, dynamic>) fromJson,
  ) async => _values[key] as T?;
}

class StartupErrorApp extends StatelessWidget {
  final Object error;
  final ThemeData theme;
  final ThemeData darkTheme;

  const StartupErrorApp({
    super.key,
    required this.error,
    required this.theme,
    required this.darkTheme,
  });

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Sheetopia',
      theme: theme,
      darkTheme: darkTheme,
      debugShowCheckedModeBanner: false,
      home: _StartupErrorPage(error: error),
    );
  }
}

class _StartupErrorPage extends StatelessWidget {
  final Object error;

  const _StartupErrorPage({required this.error});

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final error = this.error;
    final isDowngrade = error is DatabaseDowngradeException;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                spacing: 16,
                children: [
                  Icon(
                    isDowngrade ? Icons.update : Icons.error_outline,
                    size: 48,
                  ),
                  Text(
                    isDowngrade
                        ? "Newer version required"
                        : "Sheetopia failed to start",
                    style: textTheme.headlineSmall,
                    textAlign: TextAlign.center,
                  ),
                  Text(
                    isDowngrade
                        ? "Your library was last opened with a newer version "
                              "of Sheetopia and can't be read by this one. "
                              "Install the latest version to continue."
                        : "An unexpected error occurred while opening your "
                              "library.",
                    textAlign: TextAlign.center,
                  ),
                  SelectableText(
                    isDowngrade
                        ? "Database version ${error.from}, "
                              "supported up to ${error.to}"
                        : error.toString(),
                    style: textTheme.bodySmall,
                    textAlign: TextAlign.center,
                  ),
                  if (isDowngrade && _autoUpdateRepository != null)
                    FilledButton(
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (context) => InstallUpdatePage(
                            autoUpdateRepository: _autoUpdateRepository,
                          ),
                        ),
                      ),
                      child: const Text("Install latest version"),
                    ),
                  if (isDowngrade)
                    _autoUpdateRepository != null
                        ? TextButton(
                            onPressed: () =>
                                launchUrl(systemIntegrationConfig.releasesUrl),
                            child: const Text("Download manually"),
                          )
                        : FilledButton(
                            onPressed: () =>
                                launchUrl(systemIntegrationConfig.releasesUrl),
                            child: const Text("Download latest version"),
                          ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
