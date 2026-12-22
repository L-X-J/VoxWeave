import 'dart:io';
import 'dart:typed_data';

import 'pcm.dart';

/// Decodes WAV locally. On desktop, an installed FFmpeg can also normalize
/// other WAV encodings and decode MP3 and M4A.
Future<Float32List> decodeAudio(Uint8List bytes, {String? fileName}) async {
  if (bytes.isEmpty) {
    throw const FormatException('The recording contains no audio samples.');
  }
  final desktop = Platform.isLinux || Platform.isMacOS || Platform.isWindows;
  if (_isWave(bytes)) {
    try {
      return decodePcm16Wav(bytes);
    } on FormatException {
      if (!desktop) rethrow;
    }
  }
  if (!desktop) {
    throw UnsupportedError('This device requires mono 16 kHz PCM16 WAV audio.');
  }
  return _decodeWithFfmpeg(bytes, fileName);
}

bool _isWave(Uint8List bytes) {
  if (bytes.length < 12) return false;
  final header = ByteData.sublistView(bytes, 0, 12);
  return header.getUint32(0) == 0x52494646 && // RIFF
      header.getUint32(8) == 0x57415645; // WAVE
}

Future<Float32List> _decodeWithFfmpeg(Uint8List bytes, String? fileName) async {
  final directory = await Directory.systemTemp.createTemp('offline-asr-audio-');
  try {
    final inputPath = directory.uri.resolve('source').toFilePath();
    final outputPath = directory.uri.resolve('normalized.wav').toFilePath();
    await File(inputPath).writeAsBytes(bytes);
    final ProcessResult process;
    try {
      process = await Process.run('ffmpeg', [
        '-nostdin',
        '-hide_banner',
        '-loglevel',
        'error',
        '-protocol_whitelist',
        'file',
        '-format_whitelist',
        'wav,mp3,mov',
        '-i',
        inputPath,
        '-map',
        '0:a:0',
        '-ar',
        '$offlineAsrSampleRate',
        '-ac',
        '1',
        '-c:a',
        'pcm_s16le',
        outputPath,
      ]);
    } on ProcessException {
      throw UnsupportedError('Audio conversion requires FFmpeg on PATH.');
    }
    if (process.exitCode != 0) {
      final source = fileName != null && fileName.trim().isNotEmpty
          ? '"$fileName"'
          : 'the selected file';
      throw FormatException('Unable to decode $source as WAV, MP3, or M4A.');
    }
    return decodePcm16Wav(await File(outputPath).readAsBytes());
  } finally {
    await directory.delete(recursive: true);
  }
}
