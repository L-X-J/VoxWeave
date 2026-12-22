Pod::Spec.new do |s|
  s.name = 'offline_asr_ort_apple'
  s.version = '0.1.0'
  s.summary = 'iOS ONNX Runtime bridge for offline speaker diarization.'
  s.homepage = 'https://github.com/L-X-J/VoxWeave'
  s.author = 'VoiceMinutes'
  s.license = { :type => 'Apache-2.0' }
  s.source = { :path => '.' }
  s.platform = :ios, '15.1'
  s.dependency 'Flutter'
  s.static_framework = true
  s.vendored_frameworks = 'offline_asr_ort_apple/onnxruntime.xcframework'
  s.source_files = 'offline_asr_ort_apple/Sources/**/*.{h,m}'
  s.public_header_files = 'offline_asr_ort_apple/Sources/**/include/*.h'
  s.libraries = 'c++'
  s.weak_frameworks = 'CoreML'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
end
