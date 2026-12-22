package dev.offlineasr.offline_asr_example

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val audioExecutor = Executors.newSingleThreadExecutor()
    private var audioChannel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        audioChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.offlineasr/audio_decoder")
        audioChannel?.setMethodCallHandler { call, result ->
            if (call.method != "decodeToWav") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val input = call.argument<String>("inputPath")?.let(::File)
            val output = call.argument<String>("outputPath")?.let(::File)
            if (input == null || output == null) {
                result.error("audio_input", "本地音频路径无效。", null)
                return@setMethodCallHandler
            }
            audioExecutor.execute {
                try {
                    MobileAudioDecoder.decode(input, output)
                    runOnUiThread { result.success(null) }
                } catch (_: IncompleteMobileAudio) {
                    runOnUiThread {
                        result.error("audio_duration", "解码后的录音明显短于源音轨，无法完整转写。", null)
                    }
                } catch (_: Exception) {
                    runOnUiThread { result.error("audio_decode", "本机无法解码此 MP3 或 M4A 文件。", null) }
                }
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        audioChannel?.setMethodCallHandler(null)
        audioChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        audioExecutor.shutdown()
        super.onDestroy()
    }
}
