import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:offline_asr_module/model_directory.dart';
import 'package:offline_asr_module/offline_asr.dart';

import 'json_download.dart'
    if (dart.library.js_interop) 'json_download_web.dart';
import 'mobile_audio.dart';

const _forest = Color(0xFF214C3C);
const _ink = Color(0xFF1F3029);
const _paper = Color(0xFFF6F7F2);
const _muted = Color(0xFF596A60);
const _line = Color(0xFFDFE5DD);
const _amber = Color(0xFF805915);
const _amberBackground = Color(0xFFFFF4D9);

const _speakerColors = <(Color, Color)>[
  (Color(0xFF214C3C), Color(0xFFE4F0E8)),
  (Color(0xFF285477), Color(0xFFE9F1F7)),
  (Color(0xFF6D437A), Color(0xFFF2EAF6)),
  (Color(0xFF8A4B36), Color(0xFFF9ECE6)),
];

const _configuredModelDirectory = String.fromEnvironment(
  'OFFLINE_ASR_MODEL_DIR',
);

const _wavType = XTypeGroup(
  label: 'WAV 音频',
  extensions: ['wav'],
  mimeTypes: ['audio/wav', 'audio/x-wav', 'audio/wave'],
  uniformTypeIdentifiers: ['com.microsoft.waveform-audio'],
);

const _audioType = XTypeGroup(
  label: '音频',
  extensions: ['mp3', 'm4a', 'wav'],
  mimeTypes: [
    'audio/mpeg',
    'audio/mp4',
    'audio/x-m4a',
    'audio/wav',
    'audio/x-wav',
    'audio/wave',
  ],
  uniformTypeIdentifiers: [
    'public.mp3',
    'public.mpeg-4-audio',
    'com.apple.m4a-audio',
    'com.microsoft.waveform-audio',
  ],
);

bool get _supportsCompressedAudio =>
    kIsWeb ||
    _isNativeMobile ||
    const {
      TargetPlatform.linux,
      TargetPlatform.macOS,
      TargetPlatform.windows,
    }.contains(defaultTargetPlatform);

String get _formatLabel => _supportsCompressedAudio ? 'MP3、M4A 或 WAV' : 'WAV';

bool get _isNativeMobile =>
    !kIsWeb &&
    const {
      TargetPlatform.android,
      TargetPlatform.iOS,
    }.contains(defaultTargetPlatform);

bool get _supportsNemotron => kIsWeb || _isNativeMobile;

enum _SpeakerDetectionMode { nemotron, legacy, fixed }

String _speakerModelLabel(OfflineSpeakerModel model) => switch (model) {
  OfflineSpeakerModel.nemotron => 'Nemotron',
  OfflineSpeakerModel.pyannote => 'PyAnnote',
};

String _profileLabel(OfflineAsrProfile profile) => switch (profile) {
  OfflineAsrProfile.compact => '轻量识别',
  OfflineAsrProfile.enhanced => '增强识别',
  OfflineAsrProfile.xAsr => 'X-ASR',
};

void main() => runApp(const _OfflineAsrExample());

class _OfflineAsrExample extends StatelessWidget {
  const _OfflineAsrExample();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '离线多人转写',
      debugShowCheckedModeBanner: false,
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: _forest),
        scaffoldBackgroundColor: _paper,
        fontFamily: 'Noto Sans SC',
        fontFamilyFallback: const [
          'Noto Sans CJK SC',
          'PingFang SC',
          'Microsoft YaHei',
        ],
      ),
      home: const _TranscriptionScreen(),
    );
  }
}

class _TranscriptionScreen extends StatefulWidget {
  const _TranscriptionScreen();

  @override
  State<_TranscriptionScreen> createState() => _TranscriptionScreenState();
}

class _TranscriptionScreenState extends State<_TranscriptionScreen> {
  final _recognizer = OfflineAsr();
  final _speakerCount = TextEditingController(text: '2');

  Uint8List? _audio;
  String? _audioName;
  _SpeakerDetectionMode _speakerDetectionMode = _supportsNemotron
      ? _SpeakerDetectionMode.nemotron
      : _SpeakerDetectionMode.legacy;
  bool _loadingAudio = false;
  bool _recognizing = false;
  String? _error;
  OfflineAsrProfile _profile = _isNativeMobile
      ? OfflineAsrProfile.xAsr
      : OfflineAsrProfile.compact;
  OfflineAsrResult? _result;
  OfflineAsrProfile _resultProfile = OfflineAsrProfile.compact;
  bool _showTextlessSegments = false;

  bool get _busy => _loadingAudio || _recognizing;

  @override
  void dispose() {
    _speakerCount.dispose();
    super.dispose();
  }

  Future<void> _loadAudio(Future<(String, Uint8List)?> Function() read) async {
    setState(() {
      _loadingAudio = true;
      _error = null;
    });
    try {
      final audio = await read();
      if (!mounted || audio == null) return;
      setState(() {
        _audioName = audio.$1;
        _audio = audio.$2;
        _result = null;
        _showTextlessSegments = false;
      });
    } catch (error) {
      if (mounted) setState(() => _error = '无法读取音频。$error');
    } finally {
      if (mounted) setState(() => _loadingAudio = false);
    }
  }

  Future<void> _pickAudio() => _loadAudio(() async {
    final typeGroup = _supportsCompressedAudio ? _audioType : _wavType;
    final file = await openFile(acceptedTypeGroups: [typeGroup]);
    if (file == null) return null;
    final dot = file.name.lastIndexOf('.');
    final extension = dot < 0 ? '' : file.name.substring(dot + 1).toLowerCase();
    if (!(typeGroup.extensions?.contains(extension) ?? false)) {
      throw FormatException('请选择 $_formatLabel 文件。');
    }
    final bytes = await file.readAsBytes();
    if (bytes.isEmpty) throw const FormatException('音频文件为空。');
    return (file.name, bytes);
  });

  Future<void> _loadSample() => _loadAudio(() async {
    final data = await rootBundle.load('assets/sample.wav');
    return (
      '中文多人样本.wav',
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    );
  });

  Future<void> _transcribe() async {
    final audio = _audio;
    if (audio == null || _busy) return;
    final detectionMode = _speakerDetectionMode;
    final fixedCount = detectionMode == _SpeakerDetectionMode.fixed;
    final count = fixedCount ? int.tryParse(_speakerCount.text.trim()) : null;
    if (fixedCount && (count == null || count < 1)) {
      setState(() => _error = '请输入至少 1 位说话人。');
      return;
    }
    final speakerModel = detectionMode == _SpeakerDetectionMode.nemotron
        ? OfflineSpeakerModel.nemotron
        : OfflineSpeakerModel.pyannote;
    final profile = _profile;

    setState(() {
      _recognizing = true;
      _error = null;
      _result = null;
      _showTextlessSegments = false;
    });
    try {
      final normalizedAudio = await normalizeMobileAudio(
        audio,
        fileName: _audioName,
      );
      if (!mounted) return;
      final result = await withModelDirectory(
        _configuredModelDirectory,
        (modelDirectory) => _recognizer.recognizeAudio(
          normalizedAudio,
          fileName: _audioName,
          modelDirectory: modelDirectory,
          speakerCount: count,
          profile: profile,
          speakerModel: speakerModel,
        ),
        profile: profile,
        speakerModel: speakerModel,
      );
      if (mounted) {
        setState(() {
          _result = result;
          _resultProfile = profile;
        });
      }
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = '无法解码音频。${error.message}');
    } catch (error) {
      if (mounted) setState(() => _error = '转写失败。$error');
    } finally {
      if (mounted) setState(() => _recognizing = false);
    }
  }

  Future<void> _copyJson() async {
    final result = _result;
    if (result == null) return;
    final json = const JsonEncoder.withIndent('  ').convert(result.toJson());
    final fileName = _transcriptFileName(_audioName);
    try {
      await Clipboard.setData(ClipboardData(text: json));
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('已复制转写 JSON')));
      }
    } catch (_) {
      if (!mounted) return;
      await _showJson(
        json,
        fileName,
        kIsWeb ? '剪贴板不可用。可下载文件或手动复制下方内容。' : '剪贴板不可用。可手动选中下方内容。',
      );
    }
  }

  Future<void> _downloadJson() async {
    final result = _result;
    if (result == null) return;
    final json = const JsonEncoder.withIndent('  ').convert(result.toJson());
    final fileName = _transcriptFileName(_audioName);
    try {
      downloadJson(json, fileName);
    } catch (_) {
      await _showJson(json, fileName, '下载未能启动。可手动复制下方内容。');
    }
  }

  Future<void> _showJson(String json, String fileName, String guidance) {
    return showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('转写 JSON'),
        scrollable: true,
        content: SizedBox(
          width: 540,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(guidance),
              const SizedBox(height: 12),
              SelectableText(json),
            ],
          ),
        ),
        actions: [
          if (kIsWeb)
            TextButton.icon(
              onPressed: () {
                try {
                  downloadJson(json, fileName);
                } catch (_) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('下载未能启动。可手动复制 JSON 内容。')),
                  );
                }
              },
              icon: const Icon(Icons.download_outlined, size: 17),
              label: const Text('下载 JSON'),
            ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 830;
            final controls = _buildControls();
            final timeline = _buildTimeline();
            return SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                wide ? 40 : 20,
                wide ? 48 : 28,
                wide ? 40 : 20,
                50,
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1080),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const _PageHeading(),
                      const SizedBox(height: 28),
                      if (wide)
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(width: 320, child: controls),
                            const SizedBox(width: 22),
                            Expanded(child: timeline),
                          ],
                        )
                      else ...[
                        controls,
                        const SizedBox(height: 20),
                        timeline,
                      ],
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildControls() {
    final name = _audioName;
    return _Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('输入音频', style: _panelHeading),
          const SizedBox(height: 17),
          Container(
            padding: const EdgeInsets.all(13),
            decoration: BoxDecoration(
              color: const Color(0xFFF6F8F4),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: _line),
            ),
            child: Row(
              children: [
                const Icon(Icons.audio_file_outlined, color: _forest),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    name ?? '尚未选择音频文件',
                    style: TextStyle(
                      color: name == null ? _muted : _ink,
                      fontWeight: FontWeight.w600,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: _busy ? null : _pickAudio,
                icon: const Icon(Icons.upload_file_outlined, size: 18),
                label: const Text('选择音频'),
              ),
              TextButton(
                onPressed: _busy ? null : _loadSample,
                child: const Text('载入中文样本'),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Text(
            '支持 $_formatLabel',
            style: const TextStyle(color: _muted, fontSize: 12),
          ),
          const SizedBox(height: 20),
          const Divider(height: 1, color: _line),
          const SizedBox(height: 19),
          const Text('说话人检测', style: _panelHeading),
          const SizedBox(height: 12),
          Semantics(
            container: true,
            explicitChildNodes: true,
            label: '说话人检测',
            child: SegmentedButton<_SpeakerDetectionMode>(
              showSelectedIcon: false,
              style: const ButtonStyle(
                padding: WidgetStatePropertyAll(
                  EdgeInsets.symmetric(horizontal: 5),
                ),
              ),
              segments: [
                if (_supportsNemotron)
                  const ButtonSegment(
                    value: _SpeakerDetectionMode.nemotron,
                    label: Text('新版自动'),
                  ),
                ButtonSegment(
                  value: _SpeakerDetectionMode.legacy,
                  label: Text(_supportsNemotron ? '旧版自动' : '自动检测'),
                ),
                const ButtonSegment(
                  value: _SpeakerDetectionMode.fixed,
                  label: Text('指定人数'),
                ),
              ],
              selected: {_speakerDetectionMode},
              onSelectionChanged: _busy
                  ? null
                  : (selection) => setState(() {
                      _speakerDetectionMode = selection.single;
                      _error = null;
                    }),
            ),
          ),
          if (_supportsNemotron) ...[
            const SizedBox(height: 7),
            Text(switch (_speakerDetectionMode) {
              _SpeakerDetectionMode.nemotron =>
                kIsWeb
                    ? '新版自动最多跟踪 8 个说话人编号。首次使用需下载约 104 MB 的分人模型。'
                    : '新版自动在本机跟踪最多 8 个说话人编号。',
              _SpeakerDetectionMode.legacy => '旧版自动用声纹聚类估计说话人数。',
              _SpeakerDetectionMode.fixed => '指定人数使用旧版分段模型。',
            }, style: const TextStyle(color: _muted, fontSize: 12)),
          ],
          if (_speakerDetectionMode == _SpeakerDetectionMode.fixed) ...[
            const SizedBox(height: 12),
            TextField(
              controller: _speakerCount,
              enabled: !_busy,
              onSubmitted: (_) => _transcribe(),
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: const InputDecoration(
                labelText: '人数',
                border: OutlineInputBorder(),
              ),
            ),
          ],
          const SizedBox(height: 20),
          const Text('识别模型', style: _panelHeading),
          const SizedBox(height: 12),
          Semantics(
            container: true,
            explicitChildNodes: true,
            label: '识别模型',
            child: SegmentedButton<OfflineAsrProfile>(
              showSelectedIcon: false,
              segments: [
                for (final profile in OfflineAsrProfile.values)
                  if (_isNativeMobile || profile != OfflineAsrProfile.xAsr)
                    ButtonSegment(
                      value: profile,
                      label: Text(_profileLabel(profile)),
                    ),
              ],
              selected: {_profile},
              onSelectionChanged: _busy
                  ? null
                  : (selection) => setState(() {
                      _profile = selection.single;
                      _error = null;
                    }),
            ),
          ),
          if (kIsWeb) ...[
            const SizedBox(height: 7),
            const Text(
              '增强识别首次需下载约 239 MB。浏览器保留缓存时可离线使用。',
              style: TextStyle(color: _muted, fontSize: 12),
            ),
          ],
          const SizedBox(height: 22),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: _forest,
              minimumSize: const Size.fromHeight(48),
            ),
            onPressed: _audio == null || _busy ? null : _transcribe,
            icon: const Icon(Icons.play_arrow_rounded),
            label: Text(_recognizing ? '正在转写' : '开始转写'),
          ),
          if (_busy) ...[
            const SizedBox(height: 12),
            Semantics(
              label: _loadingAudio ? '正在读取音频' : '正在转写音频',
              child: const LinearProgressIndicator(),
            ),
            const SizedBox(height: 8),
            Text(
              _loadingAudio
                  ? '正在读取音频…'
                  : kIsWeb && _profile == OfflineAsrProfile.enhanced
                  ? '正在准备增强模型并转写…'
                  : '正在识别说话人并转写…',
              style: const TextStyle(color: _muted, fontSize: 13),
            ),
          ],
          if (_error case final error?) ...[
            const SizedBox(height: 13),
            Semantics(
              liveRegion: true,
              label: error,
              excludeSemantics: true,
              child: SelectableText(
                error,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.error,
                  fontSize: 13,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTimeline() {
    final result = _result;
    final segments = [...?result?.segments]
      ..sort((a, b) {
        final start = a.startSeconds.compareTo(b.startSeconds);
        return start == 0 ? a.endSeconds.compareTo(b.endSeconds) : start;
      });
    final speakerCount = segments
        .expand((segment) => segment.speakerIds)
        .toSet()
        .length;
    final textSegments = result?.speakerModel == OfflineSpeakerModel.nemotron
        ? segments
              .where((segment) => segment.text?.trim().isNotEmpty ?? false)
              .toList()
        : segments;
    final textlessCount = segments.length - textSegments.length;
    final visibleSegments = _showTextlessSegments ? segments : textSegments;

    return _Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 6,
            children: [
              const Text('转写时间轴', style: _panelHeading),
              if (result != null)
                Wrap(
                  spacing: 4,
                  children: [
                    if (kIsWeb)
                      FilledButton.tonalIcon(
                        onPressed: _downloadJson,
                        icon: const Icon(Icons.download_outlined, size: 17),
                        label: const Text('下载 JSON'),
                      ),
                    TextButton.icon(
                      onPressed: _copyJson,
                      icon: const Icon(Icons.content_copy, size: 16),
                      label: const Text('复制 JSON'),
                    ),
                  ],
                ),
            ],
          ),
          if (result != null) ...[
            const SizedBox(height: 7),
            Text(
              '${_timeLabel(result.durationSeconds)}  ·  $speakerCount 个说话人编号  ·  ${segments.length} 段  ·  ${_speakerModelLabel(result.speakerModel)}  ·  ${_profileLabel(_resultProfile)}',
              style: const TextStyle(color: _muted, fontSize: 13),
            ),
            if (textlessCount > 0)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () => setState(() {
                    _showTextlessSegments = !_showTextlessSegments;
                  }),
                  child: Text(
                    '${_showTextlessSegments ? '收起' : '显示'} $textlessCount 个无文字片段',
                  ),
                ),
              ),
          ],
          const SizedBox(height: 17),
          if (visibleSegments.isEmpty)
            Container(
              constraints: const BoxConstraints(minHeight: 215),
              padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 15),
              decoration: BoxDecoration(
                color: const Color(0xFFF6F8F4),
                border: Border.all(color: _line),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(Icons.multitrack_audio, size: 32, color: _forest),
                  const SizedBox(height: 12),
                  Text(
                    _recognizing
                        ? '正在生成时间轴'
                        : result == null
                        ? '等待转写'
                        : segments.isEmpty
                        ? '未检测到发言片段'
                        : '未识别出文字',
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      color: _ink,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  if (result == null && !_recognizing) ...[
                    const SizedBox(height: 6),
                    const Text(
                      '选择音频或载入中文样本后开始。',
                      style: TextStyle(color: _muted, fontSize: 13),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ],
              ),
            )
          else
            for (var i = 0; i < visibleSegments.length; i++) ...[
              if (i > 0) const Divider(height: 23, color: _line),
              _SegmentRow(segment: visibleSegments[i]),
            ],
        ],
      ),
    );
  }
}

const _panelHeading = TextStyle(
  color: _ink,
  fontSize: 18,
  fontWeight: FontWeight.w700,
);

class _PageHeading extends StatelessWidget {
  const _PageHeading();

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 51,
          height: 51,
          decoration: BoxDecoration(
            color: _forest,
            borderRadius: BorderRadius.circular(14),
          ),
          child: const Icon(
            Icons.graphic_eq_rounded,
            color: Colors.white,
            size: 28,
          ),
        ),
        const SizedBox(width: 14),
        const Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '离线多人转写',
                style: TextStyle(
                  color: _ink,
                  fontSize: 30,
                  fontWeight: FontWeight.w800,
                  height: 1.1,
                ),
              ),
              SizedBox(height: 8),
              Text(
                '中文录音 · 全程本地处理',
                style: TextStyle(color: _muted, fontSize: 14),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Panel extends StatelessWidget {
  const _Panel({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: _line),
        borderRadius: BorderRadius.circular(16),
      ),
      child: child,
    );
  }
}

class _SegmentRow extends StatelessWidget {
  const _SegmentRow({required this.segment});

  final OfflineAsrSegment segment;

  Widget _tag(String label, (Color, Color) colors) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: colors.$2,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: colors.$1,
          fontSize: 12,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = segment.text?.trim();
    final hasText = text != null && text.isNotEmpty;
    final content = hasText ? text : '未识别出文字';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 7,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final id in segment.speakerIds)
              _tag('说话人 $id', _speakerColors[(id - 1) % _speakerColors.length]),
            if (segment.speakerIds.isEmpty)
              _tag('说话人待确认', (_amber, _amberBackground)),
            if (segment.overlap)
              _tag(hasText ? '重叠发言 · 归属待确认' : '重叠发言', (
                _amber,
                _amberBackground,
              )),
            Text(
              '${_timeLabel(segment.startSeconds)} – ${_timeLabel(segment.endSeconds)}',
              style: const TextStyle(
                color: _muted,
                fontSize: 12,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        const SizedBox(height: 9),
        SelectableText(
          content,
          style: TextStyle(
            color: segment.overlap ? _amber : _ink,
            fontSize: 15,
            height: 1.55,
          ),
        ),
      ],
    );
  }
}

String _transcriptFileName(String? audioName) {
  if (audioName == null) return '转写结果.json';
  final dot = audioName.lastIndexOf('.');
  final stem = (dot > 0 ? audioName.substring(0, dot) : audioName)
      .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_')
      .trim();
  return stem.isEmpty ? '转写结果.json' : '$stem-转写.json';
}

String _timeLabel(double seconds) {
  final milliseconds = (seconds * 1000).round();
  final minutes = (milliseconds ~/ 60000).toString().padLeft(2, '0');
  final remainder = ((milliseconds ~/ 1000) % 60).toString().padLeft(2, '0');
  final fraction = (milliseconds % 1000).toString().padLeft(3, '0');
  return '$minutes:$remainder.$fraction';
}
