/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:sheetopia/data/services/sync/sync_lock.dart';

/// Another engine that syncs until it is killed.
Future<void> _syncForever((String, SendPort) args) async {
  final (path, started) = args;
  final killed = ReceivePort(); // keeps the isolate alive
  final ran = await SyncLock(path).tryRun(() async {
    started.send(true);
    await killed.first;
  });
  if (!ran) started.send(false);
}

void main() {
  late String path;

  setUp(() async {
    final directory = await Directory.systemTemp.createTemp("sync_lock");
    addTearDown(() => directory.delete(recursive: true));
    path = "${directory.path}/sync.lock";
  });

  Future<bool> isFree() => SyncLock(path).tryRun(() async {});

  test("only one engine gets the lock", () async {
    final first = SyncLock(path);
    final second = SyncLock(path);
    var secondRan = false;
    final ran = await first.tryRun(() async {
      expect(await second.tryRun(() async => secondRan = true), false);
    });
    expect(ran, true);
    expect(secondRan, false);

    expect(await second.tryRun(() async => secondRan = true), true);
    expect(secondRan, true);
  });

  test("the lock is kept until all work of an engine is done", () async {
    final lock = SyncLock(path);
    final pass = Completer<void>();
    final transfer = Completer<void>();
    final passDone = lock.tryRun(() => pass.future);
    final transferDone = lock.tryRun(() => transfer.future);
    expect(await isFree(), false);

    pass.complete();
    expect(await passDone, true);
    expect(await isFree(), false);

    transfer.complete();
    expect(await transferDone, true);
    expect(await isFree(), true);
  });

  test("an error releases the lock", () async {
    final lock = SyncLock(path);
    await expectLater(
      lock.tryRun(() async => throw const FormatException()),
      throwsFormatException,
    );
    expect(await isFree(), true);
  });

  test("run waits for the other engine", () async {
    final sync = Completer<void>();
    final syncDone = SyncLock(path).tryRun(() => sync.future);
    var signedOut = false;
    final signOut = SyncLock(path).run(() async => signedOut = true);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(signedOut, false);

    sync.complete();
    await syncDone;
    await signOut;
    expect(signedOut, true);
  });

  test("other errors than a taken lock are not hidden", () async {
    final lock = SyncLock("$path/missing/sync.lock");
    await expectLater(lock.tryRun(() async {}), throwsException);
  });

  test("the lock covers other isolates and ends with them", () async {
    final started = ReceivePort();
    final isolate = await Isolate.spawn(_syncForever, (path, started.sendPort));
    addTearDown(() => isolate.kill(priority: Isolate.immediate));
    expect(await started.first, true);
    expect(await isFree(), false);

    isolate.kill(priority: Isolate.immediate);
    var ran = false;
    await SyncLock(path)
        .run(() async => ran = true)
        .timeout(const Duration(seconds: 10));
    expect(ran, true);
  });
}
