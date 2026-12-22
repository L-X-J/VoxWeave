import 'dart:io';

import 'package:flutter/services.dart';

const _audioDecoder = MethodChannel('dev.offlineasr/audio_decoder');

/// Normalizes compressed mobile inputs using the device's local audio decoder.
/// WAV and desktop inputs keep their existing recognition path.
Future<Uint8List> normalizeMobileAudio(
  Uint8List bytes, {
  String? fileName,
}) async {
  if (!Platform.isAndroid && !Platform.isIOS) return bytes;
  final name = fileName?.toLowerCase() ?? '';
  final extension = name.endsWith('.mp3')
      ? '.mp3'
      : name.endsWith('.m4a')
      ? '.m4a'
      : null;
  if (extension == null) return bytes;

  final directory = await Directory.systemTemp.createTemp('offline_asr_audio_');
  try {
    final input = File.fromUri(directory.uri.resolve('source$extension'));
    final output = File.fromUri(directory.uri.resolve('normalized.wav'));
    await input.writeAsBytes(bytes);
    try {
      await _audioDecoder.invokeMethod<void>('decodeToWav', {
        'inputPath': input.path,
        'outputPath': output.path,
      });
    } on PlatformException catch (error) {
      throw FormatException(error.message ?? '本机无法解码此音频。');
    } on MissingPluginException {
      throw const FormatException('应用缺少本地压缩音频解码组件。');
    }
    return await output.readAsBytes();
  } finally {
    await directory.delete(recursive: true);
  }
}
