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

import 'package:crypto/crypto.dart';

typedef FileDigest = ({String hash, int size});

const _chunkBytes = 1000 * 1000;

final _fileHash = RegExp(r'^[0-9a-f]{64}$');

bool isFileHash(String hash) => _fileHash.hasMatch(hash);

Future<FileDigest> hashFile(String path, {String? copyTo}) =>
    Isolate.run(() => _hashFile(path, copyTo));

FileDigest _hashFile(String path, String? copyTo) {
  late final Digest digest;
  final hash = sha256.startChunkedConversion(
    ChunkedConversionSink.withCallback((digests) => digest = digests.single),
  );
  var size = 0;

  final source = File(path).openSync();
  RandomAccessFile? copy;
  try {
    if (copyTo != null) copy = File(copyTo).openSync(mode: FileMode.writeOnly);
    while (true) {
      final chunk = source.readSync(_chunkBytes);
      if (chunk.isEmpty) break;
      hash.add(chunk);
      copy?.writeFromSync(chunk);
      size += chunk.length;
    }
    copy?.flushSync();
  } finally {
    source.closeSync();
    copy?.closeSync();
  }
  hash.close();
  return (hash: digest.toString(), size: size);
}
