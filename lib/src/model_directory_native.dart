import 'dart:io';

import 'package:flutter/services.dart';
import 'package:offline_asr_module/offline_asr.dart'
    show OfflineAsrProfile, OfflineSpeakerModel;

const _compactFiles = [
  'encoder.onnx',
  'decoder.onnx',
  'joiner.onnx',
  'tokens.txt',
];

const _enhancedFiles = ['sensevoice.onnx', 'sensevoice-tokens.txt'];

const _xAsrFiles = [
  'x-asr-encoder.onnx',
  'x-asr-decoder.onnx',
  'x-asr-joiner.onnx',
  'x-asr-tokens.txt',
];

Future<T> withModelDirectory<T>(
  String override,
  Future<T> Function(String) recognize, {
  required OfflineAsrProfile profile,
  required OfflineSpeakerModel speakerModel,
}) async {
  if (override.isNotEmpty) return recognize(override);

  final diarizationFiles = switch (speakerModel) {
    OfflineSpeakerModel.pyannote => const [
      'segmentation.onnx',
      'embedding.onnx',
    ],
    OfflineSpeakerModel.nemotron => const ['nemotron-3-diarization.int8.onnx'],
  };
  final asrFiles = switch (profile) {
    OfflineAsrProfile.compact => _compactFiles,
    OfflineAsrProfile.enhanced => _enhancedFiles,
    OfflineAsrProfile.xAsr => _xAsrFiles,
  };
  final directory = await Directory.systemTemp.createTemp(
    'offline_asr_models_',
  );
  try {
    for (final name in [...diarizationFiles, ...asrFiles]) {
      final data = await rootBundle.load('assets/models/$name');
      final bytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      final file = File.fromUri(directory.uri.resolve(name));
      await file.writeAsBytes(bytes);
    }
    return await recognize(directory.path);
  } finally {
    await directory.delete(recursive: true);
  }
}
