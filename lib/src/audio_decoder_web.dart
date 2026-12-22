import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'pcm.dart';

/// Lets the browser decode the complete file and resample it to 16 kHz.
Future<Float32List> decodeAudio(Uint8List bytes, {String? fileName}) async {
  if (bytes.isEmpty) {
    throw const FormatException('The audio file is empty.');
  }
  final name = fileName?.trim();
  final sourceLabel = name == null || name.isEmpty
      ? 'the audio file'
      : '“$name”';

  final web.AudioBuffer decoded;
  try {
    final context = web.OfflineAudioContext(1.toJS, 1, offlineAsrSampleRate);
    // Web Audio detaches the input ArrayBuffer. Take ownership of an exact
    // copy so that callers can keep using their bytes, including a typed view.
    final input = Uint8List.fromList(bytes).buffer.toJS;
    decoded = await context.decodeAudioData(input).toDart;
  } catch (_) {
    throw FormatException(
      'Could not decode $sourceLabel in this browser. '
      'Use a supported WAV, MP3, or M4A audio file.',
    );
  }

  if (decoded.length == 0 || decoded.numberOfChannels == 0) {
    throw const FormatException('The audio file contains no samples.');
  }

  final web.AudioBuffer mono;
  if (decoded.numberOfChannels == 1) {
    mono = decoded;
  } else {
    // Render the whole decoded buffer to a mono destination. Web Audio's
    // speaker layout rules handle the downmix without discarding channel 2.
    final context = web.OfflineAudioContext(
      1.toJS,
      decoded.length,
      offlineAsrSampleRate,
    );
    final source = context.createBufferSource();
    source.buffer = decoded;
    source.connect(context.destination);
    source.start();
    mono = await context.startRendering().toDart;
  }

  // The inference worker can transfer this buffer without detaching Web
  // Audio's backing storage or any unrelated bytes.
  final samples = Float32List.fromList(mono.getChannelData(0).toDart);
  for (var i = 0; i < samples.length; ++i) {
    final value = samples[i];
    if (!value.isFinite) {
      throw const FormatException(
        'The decoded audio contains invalid samples.',
      );
    }
    // Lossy decoding and resampling can overshoot full scale.
    if (value < -1) samples[i] = -1;
    if (value > 1) samples[i] = 1;
  }
  return samples;
}
