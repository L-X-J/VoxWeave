import AVFoundation
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let audioQueue = DispatchQueue(label: "dev.offlineasr.decode", qos: .userInitiated)
  private var audioChannel: FlutterMethodChannel?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let channel = FlutterMethodChannel(
      name: "dev.offlineasr/audio_decoder", binaryMessenger: engineBridge.applicationRegistrar.messenger())
    audioChannel = channel
    channel.setMethodCallHandler { [audioQueue = self.audioQueue] call, result in
      guard call.method == "decodeToWav" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let arguments = call.arguments as? [String: String],
        let source = arguments["inputPath"], let destination = arguments["outputPath"],
        source != destination
      else {
        result(FlutterError(code: "audio_input", message: "本地音频路径无效。", details: nil))
        return
      }
      audioQueue.async {
        do {
          try decodeMobileAudio(source: URL(fileURLWithPath: source), destination: URL(fileURLWithPath: destination))
          DispatchQueue.main.async { result(nil) }
        } catch MobileAudioError.incompleteAudio {
          DispatchQueue.main.async {
            result(FlutterError(code: "audio_duration", message: "解码后的录音明显短于源音轨，无法完整转写。", details: nil))
          }
        } catch {
          DispatchQueue.main.async {
            result(FlutterError(code: "audio_decode", message: "本机无法解码此 MP3 或 M4A 文件。", details: nil))
          }
        }
      }
    }
  }
}

private enum MobileAudioError: Error {
  case unsupportedFormat
  case decoderStalled
  case emptyAudio
  case incompleteAudio
}

private func decodeMobileAudio(source: URL, destination: URL) throws {
  let input = try AVAudioFile(forReading: source, commonFormat: .pcmFormatFloat32, interleaved: false)
  let sourceFormat = input.processingFormat
  guard sourceFormat.sampleRate > 0, sourceFormat.channelCount > 0,
    let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true),
    let converter = AVAudioConverter(from: sourceFormat, to: target),
    let readBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: 4096),
    let writeBuffer = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 4096)
  else { throw MobileAudioError.unsupportedFormat }

  converter.downmix = sourceFormat.channelCount > 1
  let output = try AVAudioFile(
    forWriting: destination, settings: target.settings, commonFormat: .pcmFormatInt16, interleaved: true)
  var eof = false
  var emptyBlocks = 0
  var writtenFrames: AVAudioFramePosition = 0
  while true {
    writeBuffer.frameLength = 0
    var readError: Error?
    var conversionError: NSError?
    let status = converter.convert(to: writeBuffer, error: &conversionError) { packets, inputStatus in
      if eof {
        inputStatus.pointee = .endOfStream
        return nil
      }
      if packets == 0 {
        inputStatus.pointee = .noDataNow
        return nil
      }
      do {
        readBuffer.frameLength = 0
        try input.read(into: readBuffer, frameCount: min(packets, readBuffer.frameCapacity))
        if readBuffer.frameLength > 0 {
          inputStatus.pointee = .haveData
          return readBuffer
        }
      } catch {
        readError = error
      }
      eof = true
      inputStatus.pointee = .endOfStream
      return nil
    }
    if let error = readError { throw error }
    if let error = conversionError { throw error }
    if status == .error { throw MobileAudioError.unsupportedFormat }
    if writeBuffer.frameLength > 0 {
      try output.write(from: writeBuffer)
      writtenFrames += AVAudioFramePosition(writeBuffer.frameLength)
      emptyBlocks = 0
    } else {
      emptyBlocks += 1
    }
    if status == .endOfStream { break }
    if emptyBlocks >= 8 { throw MobileAudioError.decoderStalled }
  }
  guard writtenFrames > 0 else { throw MobileAudioError.emptyAudio }
  let expected = Double(input.length) / sourceFormat.sampleRate
  let tolerance = min(0.5, max(0.1, expected / 1000))
  if Double(writtenFrames) / target.sampleRate + tolerance < expected {
    throw MobileAudioError.incompleteAudio
  }
}
