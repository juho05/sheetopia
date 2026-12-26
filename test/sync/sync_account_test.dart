/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:sheetopia/data/repositories/sync/sync_account.dart';
import 'package:sheetopia/data/services/sync/file_sync_provider.dart';
import 'package:sheetopia/data/services/sync/sync_exception.dart';

import 'memory_sync_provider.dart';
import 'sync_test_database.dart';
import 'sync_test_device.dart';

void main() {
  setUpAll(loadTestRegistries);

  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late SyncTestWorld world;
  late MemorySyncProvider provider;
  late SyncTestDevice a;
  late SyncTestDevice b;

  setUp(() async {
    world = await SyncTestWorld.create();
    provider = world.addProvider("p1");
    a = await world.device();
    b = await world.device();
  });

  Future<void> settle([List<SyncTestDevice>? devices]) async {
    for (var round = 0; round < 3; round++) {
      world.wait(const Duration(seconds: 1));
      for (final d in devices ?? [a, b]) {
        await d.syncAll();
      }
    }
  }

  test("signing in merges the libraries", () async {
    await a.addScore("1", [1]);
    await b.addScore("2", [2]);
    await a.account.signIn("p1");
    await b.account.signIn("p1");
    final (stateA, stateB) = (await a.state(), await b.state());
    expect(stateA.workspace, provider.workspace);
    expect(stateB.workspace, provider.workspace);
    expect(stateA.device, isNot(stateB.device));
    await settle();
    for (final d in [a, b]) {
      expect(await d.scores(), ["1", "2"]);
      expect(await d.held(), hasLength(2));
    }
  });

  group("signing in", () {
    test("that fails changes nothing", () async {
      world.addProvider("p2").offline = true;
      await expectLater(
        a.account.signIn("p2"),
        throwsA(isA<TemporaryException>()),
      );
      expect(a.storage.credentials, isNull);
      expect(a.account.session, isNull);
      expect(world.providers["p2"]!.closed, true);

      await a.account.signIn("p1");
      final before = await a.rawState();
      await expectLater(
        a.account.signIn("p2"),
        throwsA(isA<TemporaryException>()),
      );
      expect(await a.rawState(), before);
      expect(a.storage.credentials, "p1");
      expect(await a.sync(), true);
    });

    test("again to the same workspace keeps everything", () async {
      await a.addScore("1", [1]);
      await a.account.signIn("p1");
      await settle([a]);
      final before = await a.rawState();
      final listed = await a.listed();
      // e.g. a new password
      world.providers["new"] = provider;
      await a.account.signIn("new");
      expect(a.storage.credentials, "new");
      expect(await a.rawState(), before);
      expect(await a.listed(), listed);
    });

    test("that was interrupted is finished at launch", () async {
      a.storage.values[SyncAccount.credentialsKey] = "p1";
      provider.offline = true;
      await expectLater(a.beside(), throwsA(isA<TemporaryException>()));
      expect(a.storage.credentials, "p1");
      provider.offline = false;
      a = await a.beside();
      expect((await a.state()).workspace, provider.workspace);
      expect(await a.sync(), true);
    });
  });

  group("signing out", () {
    late String hash;

    setUp(() async {
      hash = await a.addScore("1", [1]);
      await a.account.signIn("p1");
      await b.account.signIn("p1");
      await settle();
    });

    Future<void> expectSignedOut(SyncTestDevice d) async {
      expect(d.account.session, isNull);
      expect(d.storage.credentials, isNull);
      final state = await d.state();
      expect((state.workspace, state.device), (null, null));
      expect(state.files, isEmpty);
      expect(await d.listed(), isEmpty);
      expect(await d.column("SELECT device FROM _sync_peers"), isEmpty);
      expect(await d.column("SELECT n FROM _sync_dirty"), isEmpty);
    }

    test("publishes the last edits and keeps the library", () async {
      await a.run("UPDATE t_scores SET title = 'last'");
      final old = a.repository;
      await a.account.signOut();
      await expectSignedOut(a);
      expect(await a.column("SELECT title FROM t_scores"), ["last"]);
      expect(await a.held(), {hash});
      expect(provider.closed, true);

      provider.takeRequests();
      expect(await old.sync(), false, reason: "a timer that is still running");
      expect(provider.takeRequests(), isEmpty);
      await b.sync();
      expect(await b.column("SELECT title FROM t_scores"), ["last"]);
      expect(await b.listed(), hasLength(1), reason: "nothing was unlisted");
    });

    test("works without the backend", () async {
      provider.offline = true;
      await a.account.signOut();
      await expectSignedOut(a);
    });

    test("that was interrupted is finished at launch", () async {
      a.storage.values.clear();
      a = await a.beside();
      await expectSignedOut(a);
      expect(await a.scores(), ["1"]);
    });

    test("ends the uploads between two parts", () async {
      final before = provider.blobPaths;
      await a.addScore("2", List.filled(4 * testPartBytes, 2));
      await a.addScore("3", List.filled(4 * testPartBytes, 3));
      late Future<void> signedOut;
      var parts = 0;
      provider.onBlobPut = (_) async {
        if (++parts == 2) {
          signedOut = a.account.signOut();
          await pumpEventQueue();
          while (!provider.closed) {
            await Future<void>.delayed(const Duration(milliseconds: 1));
          }
        }
      };
      await a.account.session!.transfers.run();
      await signedOut;
      expect(parts, 2);
      await expectSignedOut(a);
      expect(provider.blobPaths.difference(before), hasLength(2));
      expect(
        await a.column("SELECT upload FROM local_blobs"),
        everyElement(isNull),
      );
    });

    test("waits until another engine is done", () async {
      final second = await a.beside();
      late Future<void> signedOut;
      var steps = 0;
      provider.onHeadPut = () async {
        if (++steps > 1) return;
        signedOut = second.account.signOut();
        await pumpEventQueue();
        expect((await a.state()).workspace, isNotNull);
      };
      await a.run("UPDATE t_scores SET title = 'new'");
      expect(await a.sync(), true);
      await signedOut;
      expect((await a.state()).workspace, isNull);
    });

    test("of an engine that another one has signed in elsewhere does not "
        "bring the old workspace back", () async {
      final other = world.addProvider("p2");
      final second = await a.beside();
      await second.account.signIn("p2");
      await second.sync();
      final before = await a.rawState();
      expect(before["workspace"], other.workspace);
      await expectLater(a.sync(), throwsA(isA<NotSignedInException>()));
      expect(await a.rawState(), before);
    });
  });

  test("switching the provider and back changes nothing but the "
      "place", () async {
    final hash = await a.addScore("1", [1]);
    await a.addScore("2", [2]);
    await a.account.signIn("p1");
    await b.account.signIn("p1");
    await settle();

    final other = world.addProvider("p2");
    await a.account.signIn("p2");
    expect(await a.scores(), ["1", "2"]);
    expect(await a.listed(), isEmpty);
    await a.run("UPDATE t_scores SET title = 'elsewhere' WHERE id = '1'");
    await a.run("DELETE FROM t_scores WHERE id = '2'");
    await a.syncAll();
    expect(other.blobPaths, hasLength(1), reason: "only what is in use");
    expect((await a.listed()).keys, [hash]);

    final before = provider.blobPaths;
    await a.account.signIn("p1");
    await settle();
    expect(provider.blobPaths, before, reason: "nothing is uploaded twice");
    for (final d in [a, b]) {
      expect(await d.column("SELECT title FROM t_scores"), ["elsewhere"]);
    }
  });

  test("deleting local data deletes nothing elsewhere", () async {
    await a.run("INSERT INTO t_exercises VALUES ('e')");
    await a.addScore("1", [1]);
    await a.addScore("2", [2]);
    await a.run("UPDATE t_scores SET owner = 'e' WHERE id = '2'");
    await a.run("INSERT INTO t_bookmarks VALUES ('1', 3, 'coda')");
    await a.account.signIn("p1");
    await b.account.signIn("p1");
    await settle();
    final before = await b.library();

    await a.account.deleteLocalData();
    expect((await a.library()).values, everyElement(isEmpty));
    expect(await a.held(), isEmpty);
    expect(await a.column("SELECT pk FROM _sync_rows"), isEmpty);
    await a.rows.capture();
    expect(await a.column("SELECT pk FROM _sync_rows"), isEmpty);
    a = await a.beside();
    expect(a.account.session, isNull);
    world.wait(const Duration(days: 1));
    await settle([b]);
    expect(await b.library(), before);

    await a.account.signIn("p1");
    await settle();
    expect(await a.library(), before);
    expect(await b.library(), before);
    expect(await a.held(), await b.held());
  });

  test("a deleted workspace deletes nothing here", () async {
    await a.addScore("1", [1]);
    await a.account.signIn("p1");
    await b.account.signIn("p1");
    await settle();
    provider.files.clear();

    world.wait(const Duration(seconds: 1));
    await a.run("UPDATE t_scores SET title = 'still works'");
    await expectLater(a.sync(), throwsA(isA<WorkspaceMissingException>()));
    expect(await a.scores(), ["1"]);

    // Setting it up again is a sign-in. The other device follows by itself.
    await a.account.signIn("p1");
    await settle();
    for (final d in [a, b]) {
      expect((await d.state()).workspace, provider.workspace);
      expect(await d.column("SELECT title FROM t_scores"), ["still works"]);
    }
    expect(provider.blobPaths, hasLength(1));
    expect(
      provider.files.keys.where((path) => path.startsWith("heads/")),
      hasLength(2),
      reason: "no device was abandoned",
    );
  });

  test("the credentials change before the workspace, so that a kill in between "
      "is recognised", () async {
    final workspaces = <String?>[];
    a.storage.onChanged = () async =>
        workspaces.add((await a.state()).workspace);
    await a.account.signIn("p1");
    expect(workspaces.last, isNull);
    await a.account.signOut();
    expect(workspaces.last, provider.workspace);
    await a.account.signIn("p1");
    await a.account.deleteLocalData();
    expect(workspaces.last, provider.workspace);
  });

  test("what is not uploaded yet is counted", () async {
    await a.addScore("1", [1]);
    await a.account.signIn("p1");
    expect(await a.account.countNotUploaded(), (rows: 1, files: 1));
    await a.sync();
    expect(await a.account.countNotUploaded(), (rows: 0, files: 1));
    await settle([a]);
    expect(await a.account.countNotUploaded(), (rows: 0, files: 0));
    await a.run("UPDATE t_scores SET title = 'x'");
    expect(await a.account.countNotUploaded(), (rows: 1, files: 0));
  });

  test("a full backend leaves no half signed in device", () async {
    provider.quota = 0;
    await expectLater(
      a.account.signIn("p1"),
      throwsA(isA<StorageFullException>()),
    );
    expect(provider.files, isNot(contains(FileSyncProvider.workspacePath)));
    expect(a.storage.credentials, isNull);
    expect((await a.state()).workspace, isNull);
  });
}
