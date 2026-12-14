// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'score_metadata.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

ScoreMetadataModel _$ScoreMetadataModelFromJson(Map<String, dynamic> json) =>
    $checkedCreate('ScoreMetadataModel', json, ($checkedConvert) {
      final val = ScoreMetadataModel(
        composer: $checkedConvert('composer', (v) => v as String?),
        arranger: $checkedConvert('arranger', (v) => v as String?),
        partOf: $checkedConvert('partOf', (v) => v as String?),
        musicalKey: $checkedConvert('musicalKey', (v) => v as String?),
        source: $checkedConvert('source', (v) => v as String?),
        sourceLink: $checkedConvert('sourceLink', (v) => v as String?),
        notes: $checkedConvert('notes', (v) => v as String?),
        difficulty: $checkedConvert('difficulty', (v) => (v as num?)?.toInt()),
        instruments: $checkedConvert(
          'instruments',
          (v) => (v as List<dynamic>?)?.map((e) => e as String).toList(),
        ),
        genres: $checkedConvert(
          'genres',
          (v) => (v as List<dynamic>?)?.map((e) => e as String).toList(),
        ),
        annotations: $checkedConvert(
          'annotations',
          (v) => v as Map<String, dynamic>?,
        ),
        cropExcluded: $checkedConvert('cropExcluded', (v) => v as bool?),
        bookmarks: $checkedConvert(
          'bookmarks',
          (v) => (v as List<dynamic>?)
              ?.map(
                (e) => ScoreBookmarkModel.fromJson(e as Map<String, dynamic>),
              )
              .toList(),
        ),
      );
      return val;
    });

Map<String, dynamic> _$ScoreMetadataModelToJson(ScoreMetadataModel instance) =>
    <String, dynamic>{
      'composer': instance.composer,
      'arranger': instance.arranger,
      'partOf': instance.partOf,
      'musicalKey': instance.musicalKey,
      'source': instance.source,
      'sourceLink': instance.sourceLink,
      'notes': instance.notes,
      'difficulty': instance.difficulty,
      'instruments': instance.instruments,
      'genres': instance.genres,
      'annotations': instance.annotations,
      'cropExcluded': instance.cropExcluded,
      'bookmarks': instance.bookmarks,
    };

ScoreBookmarkModel _$ScoreBookmarkModelFromJson(Map<String, dynamic> json) =>
    $checkedCreate('ScoreBookmarkModel', json, ($checkedConvert) {
      final val = ScoreBookmarkModel(
        index: $checkedConvert('index', (v) => (v as num).toInt()),
        label: $checkedConvert('label', (v) => v as String?),
      );
      return val;
    });

Map<String, dynamic> _$ScoreBookmarkModelToJson(ScoreBookmarkModel instance) =>
    <String, dynamic>{'index': instance.index, 'label': instance.label};
