/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

sealed class SyncException implements Exception {
  final String? message;

  const new([this.message]);

  @override
  String toString() =>
      message == null ? "$runtimeType" : "$runtimeType: $message";
}

/// No network, timeouts, server errors and everything else that may work later.
final class TemporaryException extends SyncException {
  const new([super.message]);
}

/// The backend asks to slow down.
final class ThrottledException extends SyncException {
  final Duration? retryAfter;

  const new({this.retryAfter, String? message}) : super(message);
}

/// The backend refused to store something because it is full.
final class StorageFullException extends SyncException {
  const new([super.message]);
}

/// The credentials are missing, expired or revoked.
final class NotSignedInException extends SyncException {
  const new([super.message]);
}

/// The file was not accepted by the backend because it is too big.
final class TooLargeException extends SyncException {
  const new([super.message]);
}

/// Another device writes a format this app version does not know.
final class UpdateRequiredException extends SyncException {
  const new([super.message]);
}

/// The workspace is gone from the backend. This never means that its rows were
/// deleted.
final class WorkspaceMissingException extends SyncException {
  const new([super.message]);
}

/// This device does not have the space for a download.
final class DeviceFullException extends SyncException {
  final int neededBytes;

  const new(this.neededBytes, [super.message]);
}
