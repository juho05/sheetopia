/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

class SyncArchive {
  final DateTime at;
  final List<String> files;

  new({required this.at, required this.files});

  factory SyncArchive.fromJson(Map<String, Object?> json) => SyncArchive(
    at: DateTime.fromMillisecondsSinceEpoch(json['at'] as int, isUtc: true),
    files: (json['files'] as List).cast<String>(),
  );

  Map<String, Object?> toJson() => {
    'at': at.millisecondsSinceEpoch,
    'files': files,
  };
}
