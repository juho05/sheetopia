/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:sheetopia/data/services/sync/sync_provider.dart';

class BlobUpload {
  static const raw = "raw";

  final String id;
  final int parts;
  final String encoding;

  const new({required this.id, required this.parts, this.encoding = raw});

  static BlobUpload? tryParse(String upload) {
    if (upload.split(".") case [final id, final parts, raw]) {
      final count = int.tryParse(parts);
      if (id.isNotEmpty && count != null && count > 0) {
        return BlobUpload(id: id, parts: count);
      }
    }
    return null;
  }

  List<BlobPart> partsOf(String hash) => [
    for (var i = 0; i < parts; i++) (hash: hash, uploadId: id, index: i),
  ];

  @override
  String toString() => "$id.$parts.$encoding";
}
