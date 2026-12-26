/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:sheetopia/data/repositories/sync/sync_registry.dart';

const syncTables = [
  SyncTable(
    "scores",
    synced: {
      "id",
      "title",
      "composer",
      "arranger",
      "part_of",
      "musical_key",
      "difficulty",
      "source",
      "source_link",
      "notes",
      "file",
      "type",
      "owner_exercise",
      "crop_excluded",
    },
    local: {
      "search_text",
      "last_opened",
      "file_changed_at",
      "recent_time",
      "processing_version",
      "background_color",
      "margin_left",
      "margin_top",
      "margin_right",
      "margin_bottom",
    },
  ),
  SyncTable("score_annotations", synced: {"score", "page", "strokes"}),
  SyncTable("score_bookmarks", synced: {"score", "page", "label"}),
  SyncTable("genres", synced: {"score", "genre"}),
  SyncTable("instruments", synced: {"score", "instrument"}),
  SyncTable("tags", synced: {"id", "name", "color", "type"}),
  SyncTable("score_tags", synced: {"score", "tag"}),
  SyncTable("setlists", synced: {"id", "name"}),
  SyncTable("setlist_entries", synced: {"id", "setlist", "score", "position"}),
  SyncTable("exercise_categories", synced: {"id", "name", "position"}),
  SyncTable(
    "exercises",
    synced: {
      "id",
      "name",
      "category",
      "description",
      "source",
      "source_link",
      "instrument",
      "difficulty",
      "target_bpm",
      "progress_reset_at",
    },
  ),
  SyncTable("exercise_tags", synced: {"exercise", "tag"}),
  SyncTable("exercise_scores", synced: {"id", "exercise", "score", "position"}),
  SyncTable(
    "practice_routines",
    synced: {"id", "name", "description", "progress_reset_at"},
  ),
  SyncTable(
    "practice_routine_entries",
    synced: {
      "id",
      "routine",
      "exercise",
      "position",
      "extra_notes",
      "target_duration",
      "default_score",
    },
  ),
  SyncTable(
    "practice_records",
    synced: {
      "id",
      "exercise",
      "routine",
      "routine_entry",
      "started_at",
      "duration",
    },
    local: {"running_since", "checkpoint_duration"},
  ),
  SyncTable("blob_registry", synced: {"hash", "size", "upload"}),
];
