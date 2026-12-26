/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:sheetopia/data/repositories/scores/score.dart';
import 'package:sheetopia/data/repositories/scores/scores_repository.dart';
import 'package:sheetopia/data/repositories/sync/local_files.dart';
import 'package:sheetopia/file_picker.dart';
import 'package:sheetopia/ui/common/toast.dart';

/// Shown in place of a score whose file is not on this device.
class MissingFileView extends StatefulWidget {
  final Score score;

  const MissingFileView({super.key, required this.score});

  @override
  State<MissingFileView> createState() => _MissingFileViewState();
}

class _MissingFileViewState extends State<MissingFileView> {
  late Stream<LocalFileState> _state = _watch();

  bool _selecting = false;

  Stream<LocalFileState> _watch() => context
      .read<ScoresRepository>()
      .watchFileState(widget.score.fileReference);

  @override
  void didUpdateWidget(covariant MissingFileView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.score.fileReference != widget.score.fileReference) {
      _state = _watch();
    }
  }

  Future<void> _selectFile() async {
    if (_selecting) return;
    setState(() => _selecting = true);
    final repo = context.read<ScoresRepository>();
    try {
      final file = await selectScoreFile();
      if (file != null) await repo.updateScoreFile(widget.score.id, file);
    } on ScoreFileException catch (e, st) {
      Toast.exception(e, st: st, errorMsg: e.userMessage);
    } catch (e, st) {
      Toast.exception(e, st: st, errorMsg: "Failed to change score file!");
    } finally {
      if (mounted) setState(() => _selecting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    return StreamBuilder(
      stream: _state,
      builder: (context, snapshot) {
        final (icon, message) = switch (snapshot.data) {
          // when held, the score is about to be reloaded
          null || LocalFileState.held => (null, null),
          LocalFileState.downloading => (
            null,
            "This file is being downloaded.",
          ),
          LocalFileState.notUploaded => (
            Symbols.hourglass_empty,
            "Waiting for another device to upload this file.",
          ),
          LocalFileState.updateRequired => (
            Symbols.help,
            "This file needs a newer version of Sheetopia.",
          ),
          LocalFileState.missing => (
            Symbols.scan_delete,
            "The file of this score is missing.",
          ),
        };
        return Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              spacing: 16,
              children: [
                if (icon == null)
                  const CircularProgressIndicator.adaptive()
                else
                  Icon(icon, size: 48, color: muted),
                if (message != null)
                  Text(
                    message,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyLarge?.copyWith(color: muted),
                  ),
                if (snapshot.data == LocalFileState.missing ||
                    snapshot.data == LocalFileState.notUploaded)
                  FilledButton.icon(
                    onPressed: _selecting ? null : _selectFile,
                    icon: const Icon(Symbols.file_open),
                    label: const Text("Select file"),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
