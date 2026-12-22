import 'dart:convert';
import 'dart:io';

import 'package:offline_asr_module/offline_asr.dart';

Future<void> main(List<String> args) async {
  const flags = {'--enhanced', '--nemotron', '--x-asr'};
  final inputs = args.where((arg) => !flags.contains(arg)).toList();
  if (inputs.length < 2 ||
      inputs.length > 3 ||
      (args.contains('--enhanced') && args.contains('--x-asr')) ||
      inputs.any((arg) => arg.startsWith('--'))) {
    stderr.writeln(
      'Usage: dart run tool/native_smoke.dart <models> <audio-file> '
      '[speaker-count] [--enhanced | --x-asr] [--nemotron]',
    );
    exitCode = 64;
    return;
  }

  try {
    final result = await const OfflineAsr().recognizeAudio(
      await File(inputs[1]).readAsBytes(),
      fileName: inputs[1],
      modelDirectory: inputs[0],
      speakerCount: inputs.length == 3 ? int.parse(inputs[2]) : null,
      profile: args.contains('--x-asr')
          ? OfflineAsrProfile.xAsr
          : args.contains('--enhanced')
          ? OfflineAsrProfile.enhanced
          : OfflineAsrProfile.compact,
      speakerModel: args.contains('--nemotron')
          ? OfflineSpeakerModel.nemotron
          : OfflineSpeakerModel.pyannote,
    );
    var previousEnd = 0.0;
    for (final segment in result.segments) {
      if (segment.startSeconds < previousEnd ||
          segment.endSeconds <= segment.startSeconds ||
          segment.endSeconds > result.durationSeconds ||
          segment.speakerIds.any((id) => id < 1) ||
          segment.overlap != (segment.speakerIds.length > 1) ||
          (!segment.overlap && segment.text == null)) {
        throw StateError(
          'Invalid timeline interval ${segment.startSeconds}–${segment.endSeconds}.',
        );
      }
      previousEnd = segment.endSeconds;
    }
    stdout.writeln(const JsonEncoder.withIndent('  ').convert(result.toJson()));
    if (!result.segments.any((segment) => segment.text?.isNotEmpty ?? false)) {
      throw StateError('The native smoke input produced no recognized text.');
    }
  } catch (error, stackTrace) {
    stderr.writeln(error);
    stderr.writeln(stackTrace);
    exitCode = 1;
  }
}
