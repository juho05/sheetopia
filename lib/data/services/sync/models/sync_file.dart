/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

class SyncFile {
  final String name;
  final bool full;

  new({required this.name, required this.full});

  factory SyncFile.fromJson(Map<String, Object?> json) =>
      SyncFile(name: json['name'] as String, full: json['full'] as bool);

  Map<String, Object?> toJson() => {'name': name, 'full': full};
}
