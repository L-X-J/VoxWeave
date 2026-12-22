# 离线多人转写示例

移动端从上级目录运行 `python3 tool/prepare_models.py --enhanced --nemotron --x-asr`。构建 Web 时准备 `--enhanced --nemotron` 并运行 `bash tool/fetch_nemotron_web_runtime.sh`。在此目录执行 `flutter pub get` 后，可用 `flutter run -d chrome --no-web-resources-cdn` 开发调试。要验证断网刷新，运行 `flutter build web --no-web-resources-cdn`，从上级目录运行 `python3 tool/serve_web.py`，联网完成一次转写以缓存资源，再断网刷新。

构建 iOS 前从上级目录运行 `python3 tool/prepare_apple_ort.py`，准备 iOS 15.1 及以上设备的本地推理框架。

打开页面后载入中文样本或选择 MP3、M4A、WAV 文件，选择自动检测或指定人数，再点击「开始转写」。网页用浏览器在本机解码音频。桌面版使用本机可执行的 FFmpeg 转换压缩音频。Android 和 iOS 使用系统解码器转换 MP3、M4A，也可直接读取单声道 16 kHz PCM16 WAV。结果保留录音时间戳。重叠片段显示混音转写和活动说话人，文字归属待确认。网页可以下载结果 JSON，也可尝试复制。剪贴板不可用时，示例会显示可手动选取的 JSON。

Android 和 iOS 默认选用 X-ASR INT8，可以切换到 SenseVoiceSmall 或轻量版。桌面和网页默认选用轻量版。首次在网页上使用增强识别需要下载约 239 MB 的增强模型，浏览器保留缓存时可离线使用。原生版从应用资产或指定目录读取相应模型文件。

移动端和网页的说话人检测默认使用新版自动（Nemotron），最多跟踪 8 个说话人编号。网页首次使用需下载约 104 MB 的分人模型。旧版自动和指定人数使用 PyAnnote。结果会显示实际使用的分段模型。

桌面和移动端示例默认从应用资产读取模型。开发时可以用 `--dart-define=OFFLINE_ASR_MODEL_DIR=/path/to/models` 指定模型目录。Web 同样接受这个编译选项，默认读取站内的 `assets/assets/models/`。

## iOS 离线验证

在配有 Xcode 的 Mac 上准备上述模型和运行时，并启动一个 iOS 模拟器。从本目录用公开 WAV 检查应用自带的 Nemotron 3 INT8 和 X-ASR INT8。

```sh
flutter pub get
flutter run -t tool/ios_native_smoke.dart
```

完整 M4A 用同一个入口测试。把录音放在 Mac 本地，修改下方路径。命令把原文件复制到模拟器的应用临时目录，测试时走 iOS 的 AVFoundation 解码。其他录音按实际格式与完整时长修改两个 `--dart-define`。

```sh
recording='/path/to/meeting.m4a'
flutter build ios --simulator --debug -t tool/ios_native_smoke.dart \
  --dart-define=OFFLINE_ASR_SMOKE_FORMAT=m4a \
  --dart-define=OFFLINE_ASR_SMOKE_DURATION=1696.064
app=build/ios/iphonesimulator/Runner.app
app_id=$(/usr/libexec/PlistBuddy -c 'Print:CFBundleIdentifier' "$app/Info.plist")
xcrun simctl install booted "$app"
data_dir=$(xcrun simctl get_app_container booted "$app_id" data)
cp "$recording" "$data_dir/tmp/offline-asr-smoke-input.m4a"
xcrun simctl launch --terminate-running-process --console-pty booted "$app_id"
```

`IOS_OFFLINE_SMOKE PASS` 表示已通过完整时长、时间轴、说话人编号和非空转写检查。应用临时目录的 `offline-asr-smoke.json` 保存耗时、编号、未归属片段比例和 `transcript` 字段中的完整转写。日志只打印统计。转写 JSON 可用于在本地与已保存的百炼参考稿比对。

真机在 iOS 15.1 或更高版本上启动正常示例，从「我的 iPhone」导入完整 M4A，关闭 Wi-Fi 和蜂窝数据后转写，再试一次 JSON 导出。用 Xcode Instruments 记录整段推理时间和峰值内存。
