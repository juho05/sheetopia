/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:sheetopia/data/services/sync/models/head_result.dart';
import 'package:sheetopia/data/services/sync/sync_provider.dart';

class SyncRepository {
  final SyncProvider _provider;

  String _deviceId;

  Future<void> _sync() async {
    await _capture();

    final changedHeads = await _provider.listHeads();

    await _checkOwnHead();

    await _publish();
  }

  Future<void> _checkOwnHead() async {
    final result = await _provider.readHead(_deviceId);
    switch (result) {
      case HeadMissing():
        // TODO: Handle this case.
        throw UnimplementedError();
      case HeadDamaged():
        // TODO: Handle this case.
        throw UnimplementedError();
      case HeadRead():
        // TODO: Handle this case.
        throw UnimplementedError();
    }
  }
}
