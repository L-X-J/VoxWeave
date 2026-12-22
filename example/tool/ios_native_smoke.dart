import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:offline_asr_example/mobile_audio.dart';
import 'package:offline_asr_module/model_directory.dart';
import 'package:offline_asr_module/offline_asr.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: FutureBuilder<String>(
          future: _runSmoke(),
          builder: (context, snapshot) => Text(
            snapshot.hasError
                ? 'iOS 检查失败。${snapshot.error}'
                : snapshot.data ?? '正在检查 iOS 离线转写…',
          ),
        ),
      ),
    ),
  );
}

Future<String> _runSmoke() async {
  try {
    if (!Platform.isIOS) throw UnsupportedError('需要 iOS 运行环境。');

    const extension = String.fromEnvironment('OFFLINE_ASR_SMOKE_FORMAT');
    const expected = String.fromEnvironment('OFFLINE_ASR_SMOKE_DURATION');
    const profile = OfflineAsrProfile.xAsr;
    const speakerModel = OfflineSpeakerModel.nemotron;
    final usesSample = extension.isEmpty;
    if (!usesSample && !{'m4a', 'mp3', 'wav'}.contains(extension)) {
      throw ArgumentError('OFFLINE_ASR_SMOKE_FORMAT 支持 m4a、mp3 或 wav。');
    }
    final expectedDuration = usesSample ? 56.860688 : double.tryParse(expected);
    if (expectedDuration == null ||
        !expectedDuration.isFinite ||
        expectedDuration <= 0) {
      throw ArgumentError('请用 OFFLINE_ASR_SMOKE_DURATION 提供完整时长（秒）。');
    }
    final directory = Directory.systemTemp;
    final report = File.fromUri(
      directory.uri.resolve('offline-asr-smoke.json'),
    );
    if (await report.exists()) await report.delete();

    final stopwatch = Stopwatch()..start();
    final fileName = usesSample
        ? 'sample.wav'
        : 'offline-asr-smoke-input.$extension';
    final sample = usesSample
        ? await rootBundle.load('assets/$fileName')
        : null;
    final bytes = sample == null
        ? await File.fromUri(directory.uri.resolve(fileName)).readAsBytes()
        : sample.buffer.asUint8List(sample.offsetInBytes, sample.lengthInBytes);
    final audio = await normalizeMobileAudio(bytes, fileName: fileName);
    final audioReadyMs = stopwatch.elapsedMilliseconds;
    final result = await withModelDirectory(
      '',
      (directory) => const OfflineAsr().recognizeAudio(
        audio,
        fileName: fileName,
        modelDirectory: directory,
        profile: profile,
        speakerModel: speakerModel,
      ),
      profile: profile,
      speakerModel: speakerModel,
    );
    stopwatch.stop();

    if (result.speakerModel != speakerModel ||
        !result.durationSeconds.isFinite ||
        (result.durationSeconds - expectedDuration).abs() > 0.5) {
      throw StateError('分人模型或完整录音时长校验失败。');
    }
    final speakers = <int>{};
    final speakersWithText = <int>{};
    var previousEnd = 0.0;
    var textSegments = 0;
    var unassigned = 0;
    for (final segment in result.segments) {
      if (!segment.startSeconds.isFinite ||
          !segment.endSeconds.isFinite ||
          segment.startSeconds < previousEnd ||
          segment.endSeconds <= segment.startSeconds ||
          segment.endSeconds > result.durationSeconds ||
          segment.speakerIds.any((id) => id < 1) ||
          segment.overlap != (segment.speakerIds.length > 1)) {
        throw StateError('转写时间轴或说话人编号校验失败。');
      }
      previousEnd = segment.endSeconds;
      speakers.addAll(segment.speakerIds);
      if (segment.text?.trim().isNotEmpty ?? false) {
        textSegments++;
        if (segment.speakerIds.isEmpty) unassigned++;
        speakersWithText.addAll(segment.speakerIds);
      }
    }
    if (speakersWithText.isEmpty ||
        (usesSample && speakersWithText.length < 2)) {
      throw StateError('未生成所需的带说话人归属的转写。');
    }

    final metrics = {
      'durationSeconds': result.durationSeconds,
      'speakerIds': speakers.toList()..sort(),
      'speakerIdsWithText': speakersWithText.toList()..sort(),
      'textSegments': textSegments,
      'unassignedTextSegments': unassigned,
      'unassignedTextSegmentRatio': unassigned / textSegments,
      'audioReadyMs': audioReadyMs,
      'totalMs': stopwatch.elapsedMilliseconds,
    };
    await report.writeAsString(
      jsonEncode({'metrics': metrics, 'transcript': result.toJson()}),
      flush: true,
    );
    stdout.writeln('IOS_OFFLINE_SMOKE PASS ${jsonEncode(metrics)}');
    return '通过。转出 $textSegments 段文字，检测到 ${speakers.length} 个说话人编号。';
  } catch (error, stackTrace) {
    stderr.writeln('IOS_OFFLINE_SMOKE FAIL $error\n$stackTrace');
    rethrow;
  }
}
