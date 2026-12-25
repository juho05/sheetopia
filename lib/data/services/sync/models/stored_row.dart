/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';
import 'dart:math';

typedef Cell = ({Object? value, int time});

class StoredRow {
  const StoredRow({this.live, this.dead, this.cells = const {}});

  final int? live;
  final int? dead;
  final Map<String, Cell> cells;

  bool get exists => (live ?? 0) > (dead ?? 0);

  /// the greatest time in the row (0 if empty)
  int get newest => [
    live ?? 0,
    dead ?? 0,
    for (final cell in cells.values) cell.time,
  ].reduce(max);

  /// The sorted hashes of all files the row uses.
  /// Empty if the row does not exist.
  List<String> get fileHashes {
    if (!exists) return const [];
    return {
      for (final MapEntry(key: column, value: cell) in cells.entries)
        if (isFileColumn(column))
          if (cell.value case final String file when file.isNotEmpty)
            file.split('.').first,
    }.toList()..sort();
  }

  static bool isFileColumn(String column) =>
      column == 'file' || column.endsWith('_file');

  /// The row after a delete at [at] or just after [newest] if that is later.
  StoredRow delete(int at) => StoredRow(dead: max(at, newest + 1));

  static StoredRow merge(StoredRow a, StoredRow b) {
    final live = max(a.live ?? 0, b.live ?? 0);
    final dead = max(a.dead ?? 0, b.dead ?? 0);

    final cells = {...a.cells};
    for (final MapEntry(key: column, value: cell) in b.cells.entries) {
      cells.update(
        column,
        (other) => _newerCell(other, cell),
        ifAbsent: () => cell,
      );
    }
    cells.removeWhere((_, cell) => cell.time <= dead);

    return StoredRow(
      live: live > dead ? live : null,
      dead: dead > 0 ? dead : null,
      cells: cells,
    );
  }

  static Cell _newerCell(Cell a, Cell b) {
    if (a.time != b.time) return a.time > b.time ? a : b;
    return jsonEncode(a.value).compareTo(jsonEncode(b.value)) >= 0 ? a : b;
  }

  factory StoredRow.fromJson(Map<String, Object?> json) => StoredRow(
    live: json['live'] as int?,
    dead: json['dead'] as int?,
    cells: (json['c'] as Map<String, Object?>).map((column, cell) {
      final [value, time as int] = cell as List;
      return MapEntry(column, (value: value, time: time));
    }),
  );

  Map<String, Object?> toJson() => {
    'c': {
      for (final column in cells.keys.toList()..sort())
        column: [cells[column]!.value, cells[column]!.time],
    },
    'dead': ?dead,
    'live': ?live,
  };
}
