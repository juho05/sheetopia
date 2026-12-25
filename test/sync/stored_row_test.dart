/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:sheetopia/data/services/sync/models/stored_row.dart';

void _expectMerge(StoredRow a, StoredRow b, Map<String, Object?> expected) {
  expect(StoredRow.merge(a, b).toJson(), expected);
  expect(StoredRow.merge(b, a).toJson(), expected);
}

void main() {
  test("order, grouping and repetition do not matter", () {
    final random = Random(7);
    const values = ["a", "b", 1, 1.0, 0.1, null];

    int time() => 1 + random.nextInt(4);

    StoredRow row() => StoredRow.merge(
      StoredRow(
        live: random.nextDouble() < 0.6 ? time() : null,
        dead: random.nextDouble() < 0.4 ? time() : null,
        cells: {
          for (final column in ["x", "y", "z"])
            if (random.nextDouble() < 0.6)
              column: (
                value: values[random.nextInt(values.length)],
                time: time(),
              ),
        },
      ),
      const StoredRow(),
    );

    String merged(StoredRow a, StoredRow b) =>
        jsonEncode(StoredRow.merge(a, b));

    for (var i = 0; i < 60000; i++) {
      final a = row(), b = row(), c = row();
      final reason = jsonEncode([a, b, c]);
      expect(merged(a, b), merged(b, a), reason: reason);
      expect(
        merged(StoredRow.merge(a, b), c),
        merged(a, StoredRow.merge(b, c)),
        reason: reason,
      );
      expect(merged(a, a), jsonEncode(a), reason: reason);
    }
  });

  test("columns merge separately, unknown ones are kept", () {
    _expectMerge(
      const StoredRow(
        live: 1,
        cells: {
          "title": (value: "Moonlight", time: 5),
          "composer": (value: "Bach", time: 1),
        },
      ),
      const StoredRow(
        live: 1,
        cells: {
          "title": (value: "Sonata", time: 1),
          "composer": (value: "Beethoven", time: 4),
          "from_newer_version": (value: 0.1, time: 2),
        },
      ),
      {
        "c": {
          "composer": ["Beethoven", 4],
          "from_newer_version": [0.1, 2],
          "title": ["Moonlight", 5],
        },
        "live": 1,
      },
    );
  });

  test("a newer null clears a value", () {
    _expectMerge(
      const StoredRow(live: 1, cells: {"notes": (value: "a", time: 1)}),
      const StoredRow(live: 1, cells: {"notes": (value: null, time: 2)}),
      {
        "c": {
          "notes": [null, 2],
        },
        "live": 1,
      },
    );
  });

  test("at equal times the greater JSON text wins", () {
    // as numbers, 10 would win
    _expectMerge(
      const StoredRow(live: 1, cells: {"n": (value: 9, time: 1)}),
      const StoredRow(live: 1, cells: {"n": (value: 10, time: 1)}),
      {
        "c": {
          "n": [9, 1],
        },
        "live": 1,
      },
    );
  });

  test("a delete removes everything that is not newer", () {
    const deleted = StoredRow(dead: 5);

    _expectMerge(
      const StoredRow(live: 1, cells: {"title": (value: "a", time: 5)}),
      deleted,
      {"c": <String, Object?>{}, "dead": 5},
    );
    // created and deleted at the same time counts as deleted
    _expectMerge(const StoredRow(live: 5), deleted, {
      "c": <String, Object?>{},
      "dead": 5,
    });
  });

  test("an edit does not revive a deleted row, adding it again does", () {
    const deleted = StoredRow(dead: 5);

    const edited = StoredRow(live: 1, cells: {"title": (value: "a", time: 6)});
    _expectMerge(edited, deleted, {
      "c": {
        "title": ["a", 6],
      },
      "dead": 5,
    });
    expect(StoredRow.merge(edited, deleted).exists, isFalse);

    const added = StoredRow(live: 6, cells: {"title": (value: "a", time: 6)});
    _expectMerge(added, deleted, {
      "c": {
        "title": ["a", 6],
      },
      "dead": 5,
      "live": 6,
    });
    expect(StoredRow.merge(added, deleted).exists, isTrue);
  });

  test("newest is the greatest time of the row", () {
    expect(const StoredRow().newest, 0);
    expect(const StoredRow(live: 3, dead: 2).newest, 3);
    expect(const StoredRow(dead: 4).newest, 4);
    expect(
      const StoredRow(
        live: 1,
        cells: {"a": (value: null, time: 7), "b": (value: 1, time: 2)},
      ).newest,
      7,
    );
  });

  test("a delete goes past every time in the row", () {
    const row = StoredRow(live: 1, cells: {"title": (value: "a", time: 7)});

    expect(row.delete(20).toJson(), {"c": <String, Object?>{}, "dead": 20});
    // slow clock
    final deleted = row.delete(3);
    expect(deleted.toJson(), {"c": <String, Object?>{}, "dead": 8});
    _expectMerge(row, deleted, {"c": <String, Object?>{}, "dead": 8});
  });

  test("file columns are recognised by name", () {
    for (final column in ["file", "cover_file", "_file"]) {
      expect(StoredRow.isFileColumn(column), isTrue, reason: column);
    }
    for (final column in ["profile", "file_type", "files", "File", ""]) {
      expect(StoredRow.isFileColumn(column), isFalse, reason: column);
    }
  });

  test("file hashes are sorted and listed once", () {
    const cells = <String, Cell>{
      "file": (value: "bb.pdf", time: 2),
      "cover_file": (value: "aa.png", time: 2),
      "same_file": (value: "bb.xml", time: 2),
      "no_file": (value: null, time: 2),
      "empty_file": (value: "", time: 2),
      "title": (value: "cc.pdf", time: 2),
    };

    expect(const StoredRow(live: 1, cells: cells).fileHashes, ["aa", "bb"]);
    // set by another device after the delete
    expect(const StoredRow(dead: 1, cells: cells).fileHashes, isEmpty);
  });
}
