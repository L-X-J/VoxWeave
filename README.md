# VoxWeave · 离线多人转写

VoxWeave 是一个面向 Flutter 的离线多人转写库，支持中文录音、本地说话人时间对齐和逐字稿导出。Dart 包名为 `offline_asr_module`。实现方案和接入前的验收范围见 [技术方案](docs/technical-plan.md)。

## 准备

需要 Flutter 3.50 / Dart 3.14、Python 3 和 curl。从本目录运行：

```sh
python3 tool/prepare_models.py --enhanced --nemotron --x-asr
flutter pub get
```

准备程序下载固定版本的模型和公开四人中文样本。模型会保存到 `models/`，并打包进入示例应用。准备后分析音频无需云端推理服务。样本来自 [sherpa-onnx 的分段示例](https://github.com/k2-fsa/sherpa-onnx/releases/tag/speaker-segmentation-models)。

Android 和 iOS 示例默认使用 X-ASR INT8，可切换到 SenseVoiceSmall 或轻量 Zipformer。X-ASR 使用较短的识别窗口，并保留每个 token 的时间戳来分配说话人。模型随移动端示例一起安装。网页选用增强识别时才首次加载约 239 MB 的 SenseVoice 权重。 [X-ASR 模型与许可](tool/model_notices/x-asr.NOTICE) · [SenseVoice 模型许可](https://github.com/modelscope/FunASR/blob/main/MODEL_LICENSE)

Android、iOS 和网页示例默认用 Nemotron 3 INT8 分人。通过 `--nemotron` 准备同一份权重。构建网页前运行 `bash tool/fetch_nemotron_web_runtime.sh` 准备浏览器运行时，网页首次使用会从站点读取约 104 MB 的分人权重。 [分人模型许可与来源](tool/model_notices/nemotron-3-diarization.NOTICE)

构建 iOS 前在本目录运行 `python3 tool/prepare_apple_ort.py`，校验并展开微软的 ONNX Runtime XCFramework。示例的最低系统版本是 iOS 15.1。 [Apple 运行时说明](packages/offline_asr_ort_apple/README.md)

## 运行示例

```sh
cd example
flutter pub get
flutter run -d chrome --no-web-resources-cdn
```

桌面或手机可以在示例目录运行 `flutter run -d <device>`。在 `example/` 中用 `flutter build web --no-web-resources-cdn` 生成发布版，在模块根目录用 `python3 tool/serve_web.py` 预览。部署时将 `example/build/web` 作为静态站点根目录。对于 HTTPS 或 localhost，发布版在首次成功转写时缓存所用模型与运行时，浏览器保留缓存后可断网刷新复跑。`tool/serve_web.py` 配置了启用多线程 WASM 的 COOP 和 COEP 响应头。

可以载入自带样本，也可以选自己的录音。Web 直接读取浏览器支持的 MP3、M4A 和 WAV，并在本机解码、下混和重采样。Android 和 iOS 示例使用系统解码器处理 MP3 和 M4A，也支持 16 kHz、单声道 PCM16 WAV。桌面端使用 PATH 中的本机 FFmpeg 转换压缩音频或非标准 WAV。

「新版自动」跨窗口跟踪最多 8 个说话人编号。「旧版自动」和「指定人数」使用 Pyannote 加 CAM++，可用于预期发言者超过 8 位或已知人数的录音。界面按原始时间显示转写。识别到的混合语音标注「重叠发言 · 归属待确认」，未分配到说话人的文字也会保留。网页可直接下载 JSON，剪贴板不可用时复制入口会显示可手动选择的 JSON。

在 Linux x64 上也可通过命令行直接验证原生推理。从 module 根目录运行：

```sh
LD_LIBRARY_PATH="${PUB_CACHE:-$HOME/.pub-cache}/hosted/pub.dev/sherpa_onnx_linux-2.0.4/linux/x64${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
  dart run tool/native_smoke.dart models example/assets/sample.wav --nemotron --x-asr
```

命令行复测可用本地 FFmpeg 准备固定的 WAV 输入：

```sh
ffmpeg -i meeting.m4a -ac 1 -ar 16000 -c:a pcm_s16le meeting.wav
```

## 模块接口

应用可以通过相对路径依赖导入 `package:offline_asr_module/offline_asr.dart`。调用 `recognizeWav` 或 `recognizeSamples` 可传入归一化的 WAV 或 PCM，移动宿主可参考示例的系统解码适配。`OfflineAsrProfile.xAsr` 选择原生 X-ASR，`OfflineAsrProfile.enhanced` 选择 SenseVoice。`speakerModel: OfflineSpeakerModel.nemotron` 选择新版分人。原生的模型目录为文件系统路径，Web 为同源模型目录 URL。JSON 记录实际使用的 `speakerModel`、原始时间范围、匿名说话人编号、重叠标记和转写文本。空的 `speakerIds` 表示归属待确认。

宿主应用可运行 `python3 tool/prepare_models.py --mobile-assets /path/to/app/assets/models`，将这组移动端权重和许可文件加入 Flutter 的 `assets/models/`。通过 `package:offline_asr_module/model_directory.dart` 中的 `withModelDirectory` 读取这些资源。iOS 还需准备上文的推理框架。

原生端处理长录音时，可用 `OfflineAsr.recognizePcm16` 提供总时长和按需读取函数。该接口使用 Nemotron 3 与 X-ASR，按毫秒请求 16 kHz 单声道小端 PCM16。分人和转写会分别访问音频，各窗口可重复或重叠。每次只传递当前范围，后台 isolate 负责归一化。读取函数抛出异常时会结束本次推理并释放模型。

## 许可

VoxWeave 自有源码采用 [Apache-2.0](LICENSE)。第三方运行时、字体和权重遵循各自许可。模型来源与再分发声明见 [model_notices](tool/model_notices)。
