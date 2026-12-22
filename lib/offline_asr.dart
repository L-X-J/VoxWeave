import 'dart:typed_data';

import 'src/backend_native.dart'
    if (dart.library.js_interop) 'src/backend_web.dart'
    as backend;
import 'src/types.dart';

export 'src/pcm.dart' show offlineAsrSampleRate;
export 'src/types.dart';

/// Diarizes and transcribes a complete recording locally before aligning text
/// to speakers. The models are read from files on native platforms and a base URL
/// on the web.
class OfflineAsr {
  const OfflineAsr();

  /// Decodes a local audio file before running diarization and transcription.
  ///
  /// The web uses the browser's audio decoders. Desktop can use a locally
  /// installed FFmpeg for formats such as MP3 and M4A. The shared inference
  /// input is 16 kHz mono PCM.
  Future<OfflineAsrResult> recognizeAudio(
    Uint8List audioBytes, {
    String? fileName,
    required String modelDirectory,
    int? speakerCount,
    double clusterThreshold = 0.5,
    OfflineAsrProfile profile = OfflineAsrProfile.compact,
    OfflineSpeakerModel speakerModel = OfflineSpeakerModel.pyannote,
  }) async {
    _validateOptions(
      modelDirectory,
      speakerCount,
      clusterThreshold,
      speakerModel,
    );
    return backend.recognizeAudio(
      audioBytes,
      fileName: fileName,
      modelDirectory: modelDirectory,
      speakerCount: speakerCount,
      clusterThreshold: clusterThreshold,
      profile: profile,
      speakerModel: speakerModel,
    );
  }

  /// Accepts a mono 16 kHz WAV containing signed 16-bit PCM samples.
  Future<OfflineAsrResult> recognizeWav(
    Uint8List wavBytes, {
    required String modelDirectory,
    int? speakerCount,
    double clusterThreshold = 0.5,
    OfflineAsrProfile profile = OfflineAsrProfile.compact,
    OfflineSpeakerModel speakerModel = OfflineSpeakerModel.pyannote,
  }) async {
    _validateOptions(
      modelDirectory,
      speakerCount,
      clusterThreshold,
      speakerModel,
    );
    return backend.recognizeWav(
      wavBytes,
      modelDirectory: modelDirectory,
      speakerCount: speakerCount,
      clusterThreshold: clusterThreshold,
      profile: profile,
      speakerModel: speakerModel,
    );
  }

  /// Native Nemotron and X-ASR with bounded memory for long recordings.
  /// [read] supplies 16 kHz mono PCM16 little-endian bytes for a half-open
  /// millisecond range. Windows may overlap or be revisited. Throw from
  /// [read] to cancel between windows and release native resources.
  Future<OfflineAsrResult> recognizePcm16({
    required int durationMs,
    required Future<Uint8List> Function(int startMs, int endMs) read,
    required String modelDirectory,
  }) {
    if (durationMs <= 0) throw ArgumentError.value(durationMs, 'durationMs');
    return backend.recognizePcm16(durationMs, read, modelDirectory);
  }

  /// Accepts mono 16 kHz samples normalized to the range [-1, 1].
  Future<OfflineAsrResult> recognizeSamples(
    Float32List samples, {
    required String modelDirectory,
    int? speakerCount,
    double clusterThreshold = 0.5,
    OfflineAsrProfile profile = OfflineAsrProfile.compact,
    OfflineSpeakerModel speakerModel = OfflineSpeakerModel.pyannote,
  }) async {
    _validateOptions(
      modelDirectory,
      speakerCount,
      clusterThreshold,
      speakerModel,
    );
    return backend.recognize(
      samples,
      modelDirectory: modelDirectory,
      speakerCount: speakerCount,
      clusterThreshold: clusterThreshold,
      profile: profile,
      speakerModel: speakerModel,
    );
  }

  static void _validateOptions(
    String modelDirectory,
    int? speakerCount,
    double clusterThreshold,
    OfflineSpeakerModel speakerModel,
  ) {
    if (modelDirectory.trim().isEmpty) {
      throw ArgumentError.value(modelDirectory, 'modelDirectory', 'Is empty');
    }
    if (speakerCount != null && speakerCount < 1) {
      throw ArgumentError.value(
        speakerCount,
        'speakerCount',
        'Must be positive',
      );
    }
    if (speakerCount != null && speakerModel == OfflineSpeakerModel.nemotron) {
      throw ArgumentError('A fixed speaker count requires the Pyannote model.');
    }
    if (!clusterThreshold.isFinite ||
        clusterThreshold < 0 ||
        clusterThreshold > 2) {
      throw ArgumentError.value(
        clusterThreshold,
        'clusterThreshold',
        'Must be between 0 and 2',
      );
    }
  }
}
