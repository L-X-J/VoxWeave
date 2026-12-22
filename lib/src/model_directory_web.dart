import 'package:offline_asr_module/offline_asr.dart'
    show OfflineAsrProfile, OfflineSpeakerModel;

Future<T> withModelDirectory<T>(
  String override,
  Future<T> Function(String) recognize, {
  required OfflineAsrProfile profile,
  required OfflineSpeakerModel speakerModel,
}) {
  final directory = override.isEmpty ? 'assets/assets/models/' : override;
  return recognize(directory);
}
