/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:sheetopia/data/repositories/scores/scores_repository.dart';
import 'package:sheetopia/data/repositories/setlists/setlists_repository.dart';
import 'package:sheetopia/ui/score/chrome/sequence_bubble.dart';
import 'package:sheetopia/ui/score/chrome/sequence_sheet.dart';
import 'package:sheetopia/ui/score/score_viewer.dart';
import 'package:sheetopia/ui/setlists/setlist_navigation_viewmodel.dart';

class SetlistPlayPage extends StatefulWidget {
  final String setlistId;
  final int? startIndex;

  const SetlistPlayPage({super.key, required this.setlistId, this.startIndex});

  @override
  State<SetlistPlayPage> createState() => _SetlistPlayPageState();
}

class _SetlistPlayPageState extends State<SetlistPlayPage> {
  SetlistNavigationViewModel? _navigation;

  @override
  void initState() {
    super.initState();
    final setlistsRepo = context.read<SetlistsRepository>();
    final scoresRepo = context.read<ScoresRepository>();
    setlistsRepo.getSetlist(widget.setlistId).then((setlist) {
      if (!mounted || setlist == null) return;
      setState(
        () => _navigation = SetlistNavigationViewModel(
          setlist,
          repo: setlistsRepo,
          scoresRepo: scoresRepo,
          startIndex: widget.startIndex,
        )..addListener(_onNavigationChanged),
      );
    });
  }

  @override
  void dispose() {
    _navigation?.removeListener(_onNavigationChanged);
    _navigation?.dispose();
    super.dispose();
  }

  void _openSheet() {
    final navigation = _navigation!;
    SequenceSheet.show(
      context,
      changes: navigation,
      title: () => navigation.name,
      items: () => [
        for (final entry in navigation.entries)
          SequenceSheetItem(
            score: entry.score,
            title: entry.score?.title ?? "Unavailable",
          ),
      ],
      currentIndex: () => navigation.position,
      onSelect: navigation.jumpTo,
    );
  }

  void _onNavigationChanged() {
    if (!mounted) return;
    if (_navigation!.deleted) {
      context.go("/");
      return;
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final navigation = _navigation;
    if (navigation == null) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator.adaptive()),
      );
    }
    final scoreId = navigation.currentScoreId;
    if (scoreId == null) {
      final theme = Theme.of(context);
      return Scaffold(
        appBar: AppBar(title: Text(navigation.name)),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              spacing: 16,
              children: [
                Text(
                  navigation.length == 0
                      ? "This setlist is empty."
                      : "None of these scores are downloaded yet.",
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                OutlinedButton(
                  onPressed: () => context.pop(),
                  child: const Text("Back"),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return ScoreViewer(
      initialScoreId: scoreId,
      sequence: navigation,
      onSwipeUp: _openSheet,
      topOverlay: SequenceBubble(
        name: navigation.name,
        counter: "${navigation.position + 1} of ${navigation.length}",
        onTap: _openSheet,
      ),
    );
  }
}
