/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:sheetopia/data/services/sync/models/device_head.dart';

sealed class HeadResult {
  const new();
}

final class HeadMissing extends HeadResult {
  const new();
}

final class HeadDamaged extends HeadResult {
  final String etag;

  const new({required this.etag});
}

final class HeadRead extends HeadResult {
  final DeviceHead head;

  /// The etag returned with the content of the head file.
  final String etag;

  const new({required this.head, required this.etag});
}
