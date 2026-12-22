/// Offline speech recognition model preset.
enum OfflineAsrProfile {
  compact,
  enhanced,

  /// Timestamped offline X-ASR transducer, available on native platforms.
  xAsr,
}

/// Speaker activity model. Nemotron tracks up to eight anonymous speakers.
enum OfflineSpeakerModel { pyannote, nemotron }

/// A span on the source recording's timeline.
class OfflineAsrSegment {
  OfflineAsrSegment({
    required this.startSeconds,
    required this.endSeconds,
    required List<int> speakerIds,
    required this.text,
    required this.overlap,
  }) : speakerIds = List.unmodifiable(speakerIds);

  final double startSeconds;
  final double endSeconds;

  /// Recording-local IDs starting at 1, assigned in order of first appearance.
  /// Empty when ASR detected speech outside the diarization timeline.
  final List<int> speakerIds;

  /// Recognized speech. In an overlap this describes the mixed signal, with
  /// uncertain attribution. It can be null when that signal yielded no text.
  final String? text;
  final bool overlap;

  Map<String, Object?> toJson() => {
    'startSeconds': startSeconds,
    'endSeconds': endSeconds,
    'speakerIds': speakerIds,
    'text': text,
    'overlap': overlap,
  };
}

/// Diarization and transcription for one recording.
class OfflineAsrResult {
  OfflineAsrResult({
    required this.durationSeconds,
    required List<OfflineAsrSegment> segments,
    this.speakerModel = OfflineSpeakerModel.pyannote,
  }) : segments = List.unmodifiable(segments);

  final double durationSeconds;
  final OfflineSpeakerModel speakerModel;

  /// Spoken spans sorted by source start time. Silent gaps are omitted.
  final List<OfflineAsrSegment> segments;

  Map<String, Object?> toJson() => {
    'durationSeconds': durationSeconds,
    'speakerModel': speakerModel.name,
    'segments': segments.map((segment) => segment.toJson()).toList(),
  };
}
