/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:sheetopia/data/services/sync/sync_provider.dart';

class SyncRepository {
  final SyncProvider _provider;

  Future<void> _sync() async {
    await _capture();

    final changedHeads = await _provider.listHeads();

    await _checkOwnHead();

    await _publish();
  }
}
