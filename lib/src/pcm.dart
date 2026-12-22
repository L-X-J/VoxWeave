import 'dart:typed_data';

const int offlineAsrSampleRate = 16000;

void validatePcmSamples(Float32List samples) {
  if (samples.isEmpty) {
    throw const FormatException('The recording contains no audio samples.');
  }
  for (final sample in samples) {
    if (!sample.isFinite || sample < -1 || sample > 1) {
      throw const FormatException('PCM samples must be finite and in [-1, 1].');
    }
  }
}

const _pcmSubFormat = [
  0x01,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
  0x10,
  0x00,
  0x80,
  0x00,
  0x00,
  0xaa,
  0x00,
  0x38,
  0x9b,
  0x71,
];

/// Reads the canonical RIFF/WAVE input without using a platform audio API.
Float32List decodePcm16Wav(Uint8List wavBytes) {
  final bytes = ByteData.sublistView(wavBytes);
  if (bytes.lengthInBytes < 12 ||
      bytes.getUint32(0) != 0x52494646 || // RIFF
      bytes.getUint32(8) != 0x57415645) {
    // WAVE
    throw const FormatException('Expected a RIFF/WAVE recording.');
  }

  final end = 8 + bytes.getUint32(4, Endian.little);
  if (end < 12 || end > bytes.lengthInBytes) {
    throw const FormatException('The WAV header declares a truncated file.');
  }

  var hasFormat = false;
  int? dataStart;
  int? dataLength;
  var offset = 12;
  while (offset < end) {
    if (offset + 8 > end) {
      throw const FormatException('The WAV has an incomplete chunk header.');
    }
    final id = bytes.getUint32(offset);
    final length = bytes.getUint32(offset + 4, Endian.little);
    final start = offset + 8;
    offset = start + length + (length.isOdd ? 1 : 0);
    if (offset > end) {
      throw const FormatException('The WAV has an incomplete chunk.');
    }

    if (id == 0x666d7420 && !hasFormat) {
      // fmt followed by a space
      _checkPcmFormat(bytes, start, length);
      hasFormat = true;
    } else if (id == 0x64617461 && dataStart == null) {
      // data
      dataStart = start;
      dataLength = length;
    }
    if (hasFormat && dataStart != null) break;
  }

  if (!hasFormat || dataStart == null || dataLength == null) {
    throw const FormatException('The WAV is missing its format or audio.');
  }
  if (dataLength.isOdd || dataLength == 0) {
    throw const FormatException('The WAV has no complete PCM16 sample data.');
  }

  final samples = Float32List(dataLength ~/ 2);
  for (var i = 0; i < samples.length; ++i) {
    samples[i] = bytes.getInt16(dataStart + 2 * i, Endian.little) / 32768;
  }
  return samples;
}

void _checkPcmFormat(ByteData bytes, int start, int length) {
  if (length < 16) {
    throw const FormatException('The WAV format chunk is incomplete.');
  }
  final format = bytes.getUint16(start, Endian.little);
  final isPcm =
      format == 1 ||
      (format == 0xfffe && _isExtendedPcm16(bytes, start, length));
  if (!isPcm ||
      bytes.getUint16(start + 2, Endian.little) != 1 ||
      bytes.getUint32(start + 4, Endian.little) != offlineAsrSampleRate ||
      bytes.getUint16(start + 12, Endian.little) != 2 ||
      bytes.getUint16(start + 14, Endian.little) != 16) {
    throw const FormatException('Expected mono 16 kHz signed PCM16 WAV audio.');
  }
}

bool _isExtendedPcm16(ByteData bytes, int start, int length) {
  if (length < 40 ||
      bytes.getUint16(start + 16, Endian.little) < 22 ||
      bytes.getUint16(start + 18, Endian.little) != 16) {
    return false;
  }
  for (var i = 0; i < _pcmSubFormat.length; ++i) {
    if (bytes.getUint8(start + 24 + i) != _pcmSubFormat[i]) return false;
  }
  return true;
}

typedef ReadSamples = Future<Float32List> Function(int start, int end);
