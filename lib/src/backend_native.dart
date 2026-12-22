import 'dart:collection';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'audio_decoder_native.dart';
import 'nemotron_native.dart';
import 'pcm.dart';
import 'types.dart';

Future<OfflineAsrResult> recognizeAudio(
  Uint8List bytes, {
  String? fileName,
  required String modelDirectory,
  int? speakerCount,
  required double clusterThreshold,
  required OfflineAsrProfile profile,
  required OfflineSpeakerModel speakerModel,
}) {
  final data = TransferableTypedData.fromList([bytes]);
  return Isolate.run(() async {
    final samples = await decodeAudio(
      data.materialize().asUint8List(),
      fileName: fileName,
    );
    return _recognize(
      samples,
      modelDirectory,
      speakerCount,
      clusterThreshold,
      profile,
      speakerModel,
    );
  });
}

Future<OfflineAsrResult> recognizeWav(
  Uint8List bytes, {
  required String modelDirectory,
  int? speakerCount,
  required double clusterThreshold,
  required OfflineAsrProfile profile,
  required OfflineSpeakerModel speakerModel,
}) {
  final data = TransferableTypedData.fromList([bytes]);
  return Isolate.run(() async {
    final samples = decodePcm16Wav(data.materialize().asUint8List());
    return _recognize(
      samples,
      modelDirectory,
      speakerCount,
      clusterThreshold,
      profile,
      speakerModel,
    );
  });
}

Future<OfflineAsrResult> recognize(
  Float32List samples, {
  required String modelDirectory,
  int? speakerCount,
  required double clusterThreshold,
  required OfflineAsrProfile profile,
  required OfflineSpeakerModel speakerModel,
}) {
  final data = TransferableTypedData.fromList([samples]);
  return Isolate.run(() async {
    final pcm = data.materialize().asFloat32List();
    validatePcmSamples(pcm);
    return _recognize(
      pcm,
      modelDirectory,
      speakerCount,
      clusterThreshold,
      profile,
      speakerModel,
    );
  });
}

Future<OfflineAsrResult> recognizePcm16(
  int durationMs,
  Future<Uint8List> Function(int, int) read,
  String modelDirectory,
) async {
  // Only one request is outstanding. Audio stays in the host's storage
  // and the UI isolate never expands an entire recording to Float32.
  final requests = ReceivePort();
  Object? readError;
  requests.listen((message) async {
    final (start, end, reply) = message as (int, int, SendPort);
    try {
      final bytes = await read(start, end);
      if (bytes.length != (end - start) * 32) {
        throw const FormatException('Incomplete PCM16 window.');
      }
      reply.send(TransferableTypedData.fromList([bytes]));
    } catch (error) {
      readError = error;
      reply.send(null);
    }
  });
  try {
    return await _runWindowed(requests.sendPort, durationMs, modelDirectory);
  } catch (_) {
    if (readError != null) throw readError!;
    rethrow;
  } finally {
    requests.close();
  }
}

Future<OfflineAsrResult> _runWindowed(
  SendPort requests,
  int durationMs,
  String modelDirectory,
) {
  return Isolate.run(() {
    Future<Float32List> readSamples(int start, int end) async {
      final reply = ReceivePort();
      try {
        final from = start ~/ 16;
        requests.send((from, (end + 15) ~/ 16, reply.sendPort));
        final data = await reply.first as TransferableTypedData?;
        if (data == null) throw StateError('PCM read stopped.');
        final pcm = data.materialize().asInt16List();
        final offset = start - from * 16;
        final samples = Float32List(end - start);
        for (var i = 0; i < samples.length; i++) {
          samples[i] = pcm[offset + i] / 32768;
        }
        return samples;
      } finally {
        reply.close();
      }
    }

    return _recognizeSource(
      durationMs * 16,
      readSamples,
      modelDirectory,
      null,
      0.5,
      OfflineAsrProfile.xAsr,
      OfflineSpeakerModel.nemotron,
    );
  });
}

Future<OfflineAsrResult> _recognize(
  Float32List samples,
  String modelDirectory,
  int? speakerCount,
  double clusterThreshold,
  OfflineAsrProfile profile,
  OfflineSpeakerModel speakerModel,
) => _recognizeSource(
  samples.length,
  (start, end) async => Float32List.sublistView(samples, start, end),
  modelDirectory,
  speakerCount,
  clusterThreshold,
  profile,
  speakerModel,
);

Future<OfflineAsrResult> _recognizeSource(
  int sampleCount,
  ReadSamples read,
  String modelDirectory,
  int? speakerCount,
  double clusterThreshold,
  OfflineAsrProfile profile,
  OfflineSpeakerModel speakerModel,
) async {
  final directory = Directory(modelDirectory).absolute;
  final separator = Platform.pathSeparator;
  final prefix = directory.path.endsWith(separator)
      ? directory.path
      : '${directory.path}$separator';
  String modelPath(String name) {
    final path = '$prefix$name';
    if (!File(path).existsSync()) {
      throw FileSystemException('Missing model', path);
    }
    return path;
  }

  final models = switch (profile) {
    OfflineAsrProfile.compact => [
      for (final name in [
        'encoder.onnx',
        'decoder.onnx',
        'joiner.onnx',
        'tokens.txt',
      ])
        modelPath(name),
    ],
    OfflineAsrProfile.enhanced => [
      modelPath('sensevoice.onnx'),
      modelPath('sensevoice-tokens.txt'),
    ],
    OfflineAsrProfile.xAsr => [
      modelPath('x-asr-encoder.onnx'),
      modelPath('x-asr-decoder.onnx'),
      modelPath('x-asr-joiner.onnx'),
      modelPath('x-asr-tokens.txt'),
    ],
  };

  await sherpa.initBindingsAsync();
  final turns = switch (speakerModel) {
    OfflineSpeakerModel.pyannote => _diarizePyannote(
      await read(0, sampleCount),
      modelPath('segmentation.onnx'),
      modelPath('embedding.onnx'),
      speakerCount,
      clusterThreshold,
    ),
    OfflineSpeakerModel.nemotron => await diarizeNemotron(
      sampleCount,
      read,
      modelPath('nemotron-3-diarization.int8.onnx'),
    ),
  };

  final spans = _partitionTurns(turns, sampleCount);
  final (decode, release) = _openDecoder(profile, models);
  try {
    final timeline = await _alignTranscript(
      read,
      decode,
      sampleCount,
      spans,
      coreSeconds: profile == OfflineAsrProfile.xAsr ? 15 : 30,
    );
    return OfflineAsrResult(
      durationSeconds: sampleCount / offlineAsrSampleRate,
      speakerModel: speakerModel,
      segments: [
        for (final span in timeline)
          OfflineAsrSegment(
            startSeconds: span.start / offlineAsrSampleRate,
            endSeconds: span.end / offlineAsrSampleRate,
            speakerIds: span.speakerIds,
            text: span.speakerIds.length > 1 && span.text.isEmpty
                ? null
                : profile == OfflineAsrProfile.xAsr
                ? _formatXAsrText(span.text)
                : span.text,
            overlap: span.speakerIds.length > 1,
          ),
      ],
    );
  } finally {
    release();
  }
}

typedef _SpeakerTurn = ({double start, double end, int speaker});

List<_SpeakerTurn> _diarizePyannote(
  Float32List samples,
  String segmentationPath,
  String embeddingPath,
  int? speakerCount,
  double clusterThreshold,
) {
  final diarizer = sherpa.OfflineSpeakerDiarization(
    sherpa.OfflineSpeakerDiarizationConfig(
      segmentation: sherpa.OfflineSpeakerSegmentationModelConfig(
        pyannote: sherpa.OfflineSpeakerSegmentationPyannoteModelConfig(
          model: segmentationPath,
        ),
        debug: false,
      ),
      embedding: sherpa.SpeakerEmbeddingExtractorConfig(
        model: embeddingPath,
        debug: false,
      ),
      clustering: sherpa.FastClusteringConfig(
        numClusters: speakerCount ?? -1,
        threshold: clusterThreshold,
      ),
    ),
  );
  try {
    if (diarizer.sampleRate != offlineAsrSampleRate) {
      throw StateError('The diarization model does not accept 16 kHz audio.');
    }
    return [
      for (final turn in diarizer.process(samples: samples))
        (start: turn.start, end: turn.end, speaker: turn.speaker),
    ];
  } finally {
    diarizer.free();
  }
}

typedef _TimedTokens = ({List<String> tokens, List<double> timestamps});
typedef _DecodeWindow = _TimedTokens Function(Float32List samples);

(_DecodeWindow, void Function()) _openDecoder(
  OfflineAsrProfile profile,
  List<String> models,
) => switch (profile) {
  OfflineAsrProfile.compact => _openOnlineDecoder(models),
  OfflineAsrProfile.enhanced => _openOfflineDecoder(
    sherpa.OfflineModelConfig(
      senseVoice: sherpa.OfflineSenseVoiceModelConfig(
        model: models[0],
        language: 'zh',
        useInverseTextNormalization: true,
      ),
      tokens: models[1],
      debug: false,
    ),
  ),
  OfflineAsrProfile.xAsr => _openOfflineDecoder(
    sherpa.OfflineModelConfig(
      transducer: sherpa.OfflineTransducerModelConfig(
        encoder: models[0],
        decoder: models[1],
        joiner: models[2],
      ),
      tokens: models[3],
      numThreads: math.min(2, Platform.numberOfProcessors),
      debug: false,
    ),
  ),
};

(_DecodeWindow, void Function()) _openOfflineDecoder(
  sherpa.OfflineModelConfig model,
) {
  final recognizer = sherpa.OfflineRecognizer(
    sherpa.OfflineRecognizerConfig(model: model),
  );
  return (
    (samples) {
      final stream = recognizer.createStream();
      try {
        stream.acceptWaveform(
          samples: samples,
          sampleRate: offlineAsrSampleRate,
        );
        recognizer.decode(stream);
        final result = recognizer.getResult(stream);
        return (tokens: result.tokens, timestamps: result.timestamps);
      } finally {
        stream.free();
      }
    },
    recognizer.free,
  );
}

(_DecodeWindow, void Function()) _openOnlineDecoder(List<String> models) {
  final recognizer = sherpa.OnlineRecognizer(
    sherpa.OnlineRecognizerConfig(
      model: sherpa.OnlineModelConfig(
        transducer: sherpa.OnlineTransducerModelConfig(
          encoder: models[0],
          decoder: models[1],
          joiner: models[2],
        ),
        tokens: models[3],
        debug: false,
      ),
      enableEndpoint: false,
    ),
  );

  return (
    (samples) {
      final result = _transcribe(recognizer, samples, 0, samples.length);
      return (tokens: result.tokens, timestamps: result.timestamps);
    },
    recognizer.free,
  );
}

Future<List<_SpeakerSpan>> _alignTranscript(
  ReadSamples read,
  _DecodeWindow decode,
  int sampleCount,
  List<_SpeakerSpan> spans, {
  required int coreSeconds,
}) async {
  final coreSize = coreSeconds * offlineAsrSampleRate;
  const context = 12 * offlineAsrSampleRate ~/ 10;
  const joinWithin = 9 * offlineAsrSampleRate ~/ 10;
  const paddingBefore = 12 * offlineAsrSampleRate ~/ 100;
  const paddingAfter = offlineAsrSampleRate ~/ 5;
  final recovered = <_SpeakerSpan>[];
  _SpeakerSpan? openGap;
  var previousGapPoint = 0;
  var spanIndex = 0;

  // Decode contiguous context before applying speaker boundaries. This also
  // covers regions where diarization missed speech or speakers overlap.
  for (var start = 0; start < sampleCount; start += coreSize) {
    final end = math.min(sampleCount, start + coreSize);
    final readStart = math.max(0, start - context);
    final readEnd = math.min(sampleCount, end + context);
    final result = decode(await read(readStart, readEnd));
    if (result.tokens.length != result.timestamps.length) {
      throw StateError('The ASR model returned inconsistent token timestamps.');
    }

    for (var i = 0; i < result.tokens.length; ++i) {
      final seconds = result.timestamps[i];
      final token = result.tokens[i];
      if (!seconds.isFinite || token.isEmpty) continue;
      final point = readStart + (seconds * offlineAsrSampleRate).round();
      if (point < start || point >= end) continue;

      while (spanIndex < spans.length && spans[spanIndex].end <= point) {
        spanIndex++;
        openGap = null;
      }
      final nextSpan = spanIndex < spans.length ? spans[spanIndex] : null;
      if (nextSpan != null && nextSpan.start <= point) {
        nextSpan.tokens.write(token);
        openGap = null;
        continue;
      }

      final gapStart = spanIndex == 0 ? 0 : spans[spanIndex - 1].end;
      final gapEnd = nextSpan?.start ?? sampleCount;
      final paddedEnd = math.min(gapEnd, point + paddingAfter);
      if (openGap == null || point - previousGapPoint > joinWithin) {
        openGap = _SpeakerSpan(
          math.max(gapStart, point - paddingBefore),
          paddedEnd,
          const [],
        );
        recovered.add(openGap);
      } else {
        openGap.end = math.max(openGap.end, paddedEnd);
      }
      openGap.tokens.write(token);
      previousGapPoint = point;
    }
  }

  return [...spans, ...recovered.where((span) => span.text.isNotEmpty)]
    ..sort((a, b) => a.start.compareTo(b.start));
}

// The X-ASR token stream includes ASCII word boundaries. Retain English word
// spaces and follow the recognizer's sentence formatting for Chinese text.
final _hanWordSpace = RegExp(
  r'(\p{Script=Han}) (?=\p{Script=Han})',
  unicode: true,
);
final _punctuationSpace = RegExp(r' (?=\p{P})', unicode: true);

String _formatXAsrText(String text) => text
    .replaceAllMapped(_hanWordSpace, (match) => match.group(1)!)
    .replaceAll(_punctuationSpace, '');

sherpa.OnlineRecognizerResult _transcribe(
  sherpa.OnlineRecognizer recognizer,
  Float32List samples,
  int readStart,
  int readEnd,
) {
  final stream = recognizer.createStream();
  try {
    const chunkSize = offlineAsrSampleRate ~/ 10;
    for (var start = readStart; start < readEnd; start += chunkSize) {
      stream.acceptWaveform(
        samples: Float32List.sublistView(
          samples,
          start,
          math.min(start + chunkSize, readEnd),
        ),
        sampleRate: offlineAsrSampleRate,
      );
      while (recognizer.isReady(stream)) {
        recognizer.decode(stream);
      }
    }
    // Zero padding flushes Zipformer's lookahead without adding neighboring
    // voices or shifting the timestamps of the original span.
    stream.acceptWaveform(
      samples: Float32List(offlineAsrSampleRate ~/ 2),
      sampleRate: offlineAsrSampleRate,
    );
    stream.inputFinished();
    while (recognizer.isReady(stream)) {
      recognizer.decode(stream);
    }
    return recognizer.getResult(stream);
  } finally {
    stream.free();
  }
}

class _SpeakerSpan {
  _SpeakerSpan(this.start, this.end, this.speakerIds);

  final int start;
  int end;
  final List<int> speakerIds;
  final tokens = StringBuffer();

  String get text => tokens.toString().replaceAll('▁', ' ').trim();
}

List<_SpeakerSpan> _partitionTurns(List<_SpeakerTurn> turns, int sampleCount) {
  final events = SplayTreeMap<int, Map<int, int>>();
  void addEvent(int sample, int speaker, int delta) {
    final changes = events.putIfAbsent(sample, () => {});
    changes.update(
      speaker,
      (current) => current + delta,
      ifAbsent: () => delta,
    );
  }

  for (final turn in turns) {
    if (!turn.start.isFinite || !turn.end.isFinite || turn.speaker < 0) {
      continue;
    }
    final start = (turn.start * offlineAsrSampleRate).round().clamp(
      0,
      sampleCount,
    );
    final end = (turn.end * offlineAsrSampleRate).round().clamp(0, sampleCount);
    if (start >= end) continue;
    addEvent(start, turn.speaker, 1);
    addEvent(end, turn.speaker, -1);
  }

  final spans = <_SpeakerSpan>[];
  // Counts are needed when the diarizer emits overlapping turns for one ID.
  final active = SplayTreeMap<int, int>();
  final speakerIds = <int, int>{};
  var previous = 0;
  for (final event in events.entries) {
    final sample = event.key;
    if (sample > previous && active.isNotEmpty) {
      final ids = [
        for (final rawId in active.keys)
          speakerIds.putIfAbsent(rawId, () => speakerIds.length + 1),
      ]..sort();
      if (spans.isNotEmpty &&
          spans.last.end == previous &&
          _sameSpeakers(spans.last.speakerIds, ids)) {
        spans.last.end = sample;
      } else {
        spans.add(_SpeakerSpan(previous, sample, ids));
      }
    }
    for (final change in event.value.entries) {
      final count = (active[change.key] ?? 0) + change.value;
      if (count == 0) {
        active.remove(change.key);
      } else {
        active[change.key] = count;
      }
    }
    previous = sample;
  }
  return spans;
}

bool _sameSpeakers(List<int> first, List<int> second) {
  if (first.length != second.length) return false;
  for (var i = 0; i < first.length; ++i) {
    if (first[i] != second[i]) return false;
  }
  return true;
}
