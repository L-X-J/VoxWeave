import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'audio_decoder_web.dart';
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
}) async {
  return _recognizeOwned(
    await decodeAudio(bytes, fileName: fileName),
    modelDirectory: modelDirectory,
    speakerCount: speakerCount,
    clusterThreshold: clusterThreshold,
    profile: profile,
    speakerModel: speakerModel,
  );
}

Future<OfflineAsrResult> recognizeWav(
  Uint8List wavBytes, {
  required String modelDirectory,
  int? speakerCount,
  required double clusterThreshold,
  required OfflineAsrProfile profile,
  required OfflineSpeakerModel speakerModel,
}) async {
  return _recognizeOwned(
    decodePcm16Wav(wavBytes),
    modelDirectory: modelDirectory,
    speakerCount: speakerCount,
    clusterThreshold: clusterThreshold,
    profile: profile,
    speakerModel: speakerModel,
  );
}

Future<OfflineAsrResult> recognize(
  Float32List samples, {
  required String modelDirectory,
  int? speakerCount,
  required double clusterThreshold,
  required OfflineAsrProfile profile,
  required OfflineSpeakerModel speakerModel,
}) {
  // Only detach a private copy. The caller may still own and reuse samples.
  return _recognizeOwned(
    Float32List.fromList(samples),
    modelDirectory: modelDirectory,
    speakerCount: speakerCount,
    clusterThreshold: clusterThreshold,
    profile: profile,
    speakerModel: speakerModel,
  );
}

Future<OfflineAsrResult> _recognizeOwned(
  Float32List samples, {
  required String modelDirectory,
  int? speakerCount,
  required double clusterThreshold,
  required OfflineAsrProfile profile,
  required OfflineSpeakerModel speakerModel,
}) async {
  if (profile == OfflineAsrProfile.xAsr) {
    throw UnsupportedError('X-ASR is available in the native backend.');
  }
  final base = Uri.parse(web.document.baseURI);
  final resolvedModels = base.resolve(modelDirectory);
  final modelUrl = resolvedModels.path.endsWith('/')
      ? resolvedModels
      : resolvedModels.replace(path: '${resolvedModels.path}/');
  final workerUrl = base.resolve(
    'assets/packages/offline_asr_module/assets/web/offline_asr_worker.js',
  );
  final worker = web.Worker(workerUrl.toString().toJS);
  final result = Completer<OfflineAsrResult>();

  void fail(Object error, [StackTrace? stackTrace]) {
    if (!result.isCompleted) result.completeError(error, stackTrace);
  }

  try {
    worker.onmessage = ((web.MessageEvent event) {
      if (result.isCompleted) return;
      try {
        final response =
            jsonDecode((event.data as JSString).toDart) as Map<String, Object?>;
        final error = response['error'];
        if (error != null) throw StateError(error.toString());
        final actualSpeakerModel = OfflineSpeakerModel.values.byName(
          (response['speakerModel'] as String?) ?? 'pyannote',
        );
        if (actualSpeakerModel != speakerModel) {
          throw StateError(
            'The selected speaker model was not used. Reload the page and retry.',
          );
        }
        final segments = (response['segments'] as List<Object?>).map((value) {
          final segment = value as Map<String, Object?>;
          return OfflineAsrSegment(
            startSeconds: (segment['startSeconds'] as num).toDouble(),
            endSeconds: (segment['endSeconds'] as num).toDouble(),
            speakerIds: (segment['speakerIds'] as List<Object?>).cast<int>(),
            text: segment['text'] as String?,
            overlap: segment['overlap'] as bool,
          );
        }).toList();
        result.complete(
          OfflineAsrResult(
            durationSeconds: (response['durationSeconds'] as num).toDouble(),
            segments: segments,
            speakerModel: actualSpeakerModel,
          ),
        );
      } catch (error, stackTrace) {
        fail(error, stackTrace);
      }
    }).toJS;
    worker.onerror = ((web.Event event) {
      final message = event.isA<web.ErrorEvent>()
          ? (event as web.ErrorEvent).message
          : 'The browser could not start the local ASR worker.';
      fail(
        StateError(message.isEmpty ? 'The local ASR worker failed.' : message),
      );
    }).toJS;
    worker.onmessageerror = ((web.Event _) {
      fail(StateError('The local ASR worker returned an unreadable message.'));
    }).toJS;

    final audio = samples.buffer.toJS;
    final job = JSObject()
      ..setProperty('audio'.toJS, audio)
      ..setProperty('modelDirectory'.toJS, modelUrl.toString().toJS)
      ..setProperty('speakerCount'.toJS, speakerCount?.toJS)
      ..setProperty('profile'.toJS, profile.name.toJS)
      ..setProperty('speakerModel'.toJS, speakerModel.name.toJS)
      ..setProperty('clusterThreshold'.toJS, clusterThreshold.toJS);
    worker.postMessage(job, <JSObject>[audio].toJS);
    return await result.future;
  } finally {
    worker.terminate();
  }
}

Future<OfflineAsrResult> recognizePcm16(
  int durationMs,
  Future<Uint8List> Function(int, int) read,
  String modelDirectory,
) => throw UnsupportedError('Windowed X-ASR requires a native platform.');
