/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart' show getCrc32;
import 'package:sheetopia/data/services/sync/models/device_head.dart';
import 'package:sheetopia/data/services/sync/models/sync_file_content.dart';
import 'package:sheetopia/data/services/sync/models/sync_row.dart';
import 'package:sheetopia/data/services/sync/sync_exception.dart';
import 'package:sheetopia/data/services/sync/sync_provider.dart';

// files with fewer bytes are not worth an isolate
const _isolateBytes = 64 * 1000;

Uint8List encodeHead(DeviceHead head) => utf8.encode(jsonEncode(head));

DeviceHead? decodeHead(Uint8List bytes) => _nullIfDamaged(() {
  final json = jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
  _checkFormat(json);
  return DeviceHead.fromJson(json);
});

Future<Uint8List> encodeRows(
  List<SyncRowPublish> rows, {
  required int format,
  required String device,
}) {
  var length = 0;
  for (final row in rows) {
    length += row.stateJson.length;
  }
  return _compute(length, () {
    final header = jsonEncode({'format': format, 'device': device});
    final lines = [header, for (final row in rows) row.toJson()];
    return gzip.encode(utf8.encode(lines.join("\n"))) as Uint8List;
  });
}

Future<SyncFileContent?> decodeRows(Uint8List bytes) => _compute(
  bytes.length,
  () => _nullIfDamaged(() {
    final lines = utf8.decode(_decompress(bytes)).split("\n");
    final header = jsonDecode(lines.first) as Map<String, Object?>;
    return SyncFileContent(
      format: _checkFormat(header),
      rows: [for (final line in lines.skip(1)) SyncRow.fromLine(line)],
    );
  }),
);

List<int> _decompress(Uint8List bytes) {
  const trailerBytes = 8; // CRC-32 and length
  if (bytes.length < trailerBytes) throw const FormatException("truncated");
  final content = gzip.decode(bytes);
  final checksum = ByteData.sublistView(
    bytes,
    bytes.length - trailerBytes,
  ).getUint32(0, Endian.little);
  if (getCrc32(content) != checksum) throw const FormatException("truncated");
  return content;
}

int _checkFormat(Map<String, Object?> json) {
  final format = json['format'] as int;
  if (format > SyncProvider.format) {
    throw UpdateRequiredException("format $format");
  }
  return format;
}

T? _nullIfDamaged<T>(T Function() decode) {
  try {
    return decode();
  } on UpdateRequiredException {
    rethrow;
  } catch (_) {
    return null;
  }
}

Future<T> _compute<T>(int bytes, T Function() work) async =>
    bytes < _isolateBytes ? work() : await Isolate.run(work);
