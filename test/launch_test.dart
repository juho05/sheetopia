/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:sheetopia/data/repositories/logger/log.dart';
import 'package:sheetopia/data/repositories/logger/log_repository.dart';
import 'package:sheetopia/data/repositories/sync/local_sync.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/providers.dart';

import 'test_files.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  final String root;

  _FakePathProvider(this.root);

  @override
  Future<String?> getApplicationSupportPath() async => root;

  @override
  Future<String?> getTemporaryPath() async => root;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // with the real connection, which has an isolate of its own
  testWidgets("a new installation starts and captures edits", (tester) async {
    final directory = Directory.systemTemp.createTempSync("launch_test");
    addTearDown(() => directory.deleteSync(recursive: true));
    PathProviderPlatform.instance = _FakePathProvider(directory.path);

    final printBefore = debugPrint;
    final logRepository = LogRepository();
    Log.init(logRepository);
    final providers = (await tester.runAsync(
      () => createProviders(logRepository: logRepository),
    ))!;
    late Database db;
    late LocalSync sync;
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ...providers.whereType<Provider<Database>>(),
          ...providers.whereType<Provider<LocalSync>>(),
        ],
        child: Builder(
          builder: (context) {
            db = context.read();
            sync = context.read();
            return const SizedBox();
          },
        ),
      ),
    );

    await tester.runAsync(() async {
      final timeout = await db.customSelect("PRAGMA busy_timeout").getSingle();
      expect(timeout.data.values.single, 5000);
      expect(Directory("${directory.path}/files").existsSync(), isTrue);

      await db.managers.setlistsTable.create((o) => o(id: "set", name: "Set"));
      expect(await editedRows(db), {"setlists set"});
      await Future<void>.delayed(
        LocalSync.defaultCaptureDelay + const Duration(milliseconds: 500),
      );
      expect(await editedRows(db), isEmpty);
      expect(await db.managers.syncRowsTable.count(), 1);

      await sync.dispose();
      await db.close();
    });
    debugPrint = printBefore; // replaced by the log
  });
}
