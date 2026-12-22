import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

typedef _Handle = Pointer<Void>;
typedef _Handles = Pointer<_Handle>;
typedef _Names = Pointer<Pointer<Utf8>>;
typedef _GetApi = _Handles Function(Uint32);
typedef _GetApiBase = Pointer<_OrtApiBase> Function();
typedef _Release = Void Function(_Handle);

final class _OrtApiBase extends Struct {
  external Pointer<NativeFunction<_GetApi>> getApi;
}

/// A CPU session using the existing ONNX Runtime on Android, Linux and Windows.
final class NemotronOrtSession {
  NemotronOrtSession._(
    this._api,
    this._session,
    this._memoryInfo,
    this._inputNames,
    this._outputNames,
  );

  static const _inputs = [
    'frontend/preemphasized',
    'chunk_mel_length',
    'context_embeds',
    'context_length',
  ];
  static const _outputs = ['logits', 'embeds', 'silence'];

  final _OrtApi _api;
  final _Handle _session;
  final _Handle _memoryInfo;
  final _Names _inputNames;
  final _Names _outputNames;

  static Future<T> use<T>(
    String modelPath,
    int threads,
    Future<T> Function(NemotronOrtSession session) action,
  ) async {
    final api = await _OrtApi.load();
    return using<Future<T>>((arena) {
      final environment = api.createEnvironment(arena);
      final session = api.createSession(arena, environment, modelPath, threads);
      final memoryInfo = api.createCpuMemoryInfo(arena);
      return action(
        NemotronOrtSession._(
          api,
          session,
          memoryInfo,
          _names(arena, _inputs),
          _names(arena, _outputs),
        ),
      );
    });
  }

  static _Names _names(Arena arena, List<String> names) {
    final pointers = arena<Pointer<Utf8>>(names.length);
    for (var i = 0; i < names.length; i++) {
      pointers[i] = names[i].toNativeUtf8(allocator: arena);
    }
    return pointers;
  }

  /// Tensor data is borrowed and may only be read within [consume].
  void run({
    required Float32List waveform,
    required int frameCount,
    required Float32List context,
    required int contextLength,
    required int embeddingSize,
    required void Function(Float32List, Float32List, Float32List) consume,
  }) {
    using((arena) {
      final inputs = arena<_Handle>(_inputs.length);
      final outputs = arena<_Handle>(_outputs.length);
      inputs[0] = _floatTensor(arena, waveform, [1, waveform.length]);
      inputs[1] = _intTensor(arena, frameCount);
      inputs[2] = _floatTensor(arena, context, [
        1,
        contextLength,
        embeddingSize,
      ]);
      inputs[3] = _intTensor(arena, contextLength);
      // ORT can allocate some output values before encountering an error.
      arena.onReleaseAll(() {
        for (var i = 0; i < _outputs.length; i++) {
          if (outputs[i] != nullptr) _api.releaseValue(outputs[i]);
        }
      });
      _api.run(
        _session,
        _inputNames,
        inputs,
        _inputs.length,
        _outputNames,
        _outputs.length,
        outputs,
      );
      consume(
        _api.readFloatTensor(arena, outputs[0]),
        _api.readFloatTensor(arena, outputs[1]),
        _api.readFloatTensor(arena, outputs[2]),
      );
    });
  }

  _Handle _floatTensor(Arena arena, Float32List values, List<int> shape) {
    // Even an empty tensor needs a non-null backing pointer.
    final data = arena<Float>(values.isEmpty ? 1 : values.length);
    data.asTypedList(values.length).setAll(0, values);
    return _api.createTensor(
      arena,
      _memoryInfo,
      data.cast(),
      values.lengthInBytes,
      shape,
      _OrtApi.floatType,
    );
  }

  _Handle _intTensor(Arena arena, int value) {
    final data = arena<Int64>()..value = value;
    return _api.createTensor(
      arena,
      _memoryInfo,
      data.cast(),
      sizeOf<Int64>(),
      const [],
      _OrtApi.int64Type,
    );
  }
}

final class _OrtApi {
  _OrtApi(this._functions);

  static const floatType = 1;
  static const int64Type = 7;
  final _Handles _functions;

  static Future<_OrtApi> load() async {
    final library = await _loadLibrary();
    final symbol = library.providesSymbol('OfflineAsrOrtGetApiBase')
        ? 'OfflineAsrOrtGetApiBase'
        : 'OrtGetApiBase';
    final getBase = library.lookupFunction<_GetApiBase, _GetApiBase>(symbol);
    final base = getBase();
    if (base == nullptr) throw StateError('ONNX Runtime API base is missing.');
    // All fields used below are present in the ABI-stable version 17 table.
    final api = base.ref.getApi.asFunction<_Handles Function(int)>()(17);
    if (api == nullptr) {
      throw StateError('ONNX Runtime C API version 17 is unavailable.');
    }
    return _OrtApi(api);
  }

  static Future<DynamicLibrary> _loadLibrary() async {
    final process = DynamicLibrary.process();
    if (process.providesSymbol('OfflineAsrOrtGetApiBase') ||
        process.providesSymbol('OrtGetApiBase')) {
      return process;
    }
    if (Platform.isIOS || Platform.isMacOS) {
      throw UnsupportedError('The Apple ONNX Runtime bridge is unavailable.');
    }
    final name = Platform.isWindows ? 'onnxruntime.dll' : 'libonnxruntime.so';
    try {
      return DynamicLibrary.open(name);
    } on ArgumentError {
      final path = await sherpa.resolveSherpaOnnxPath();
      return DynamicLibrary.open('$path${Platform.pathSeparator}$name');
    }
  }

  // OrtApi offsets are offsetof(OrtApi, field) / sizeof(void*) from Microsoft's
  // onnxruntime_c_api.h. ONNX Runtime appends new functions to this C table.
  // https://github.com/microsoft/onnxruntime/blob/v1.28.2/include/onnxruntime/core/session/onnxruntime_c_api.h
  Pointer<NativeFunction<T>> _at<T extends Function>(int index) =>
      _functions[index].cast<NativeFunction<T>>();

  late final _getErrorMessage = _at<Pointer<Utf8> Function(_Handle)>(2)
      .asFunction<Pointer<Utf8> Function(_Handle)>();
  late final _createEnv = _at<_Handle Function(Int32, Pointer<Utf8>, _Handles)>(
    3,
  ).asFunction<_Handle Function(int, Pointer<Utf8>, _Handles)>();
  late final _createSession =
      _at<_Handle Function(_Handle, _Handle, _Handle, _Handles)>(7)
          .asFunction<_Handle Function(_Handle, _Handle, _Handle, _Handles)>();
  late final _run =
      _at<
            _Handle Function(
              _Handle,
              _Handle,
              _Names,
              _Handles,
              Size,
              _Names,
              Size,
              _Handles,
            )
          >(9)
          .asFunction<
            _Handle Function(
              _Handle,
              _Handle,
              _Names,
              _Handles,
              int,
              _Names,
              int,
              _Handles,
            )
          >();
  late final _createSessionOptions = _at<_Handle Function(_Handles)>(10)
      .asFunction<_Handle Function(_Handles)>();
  late final _setIntraOpNumThreads = _at<_Handle Function(_Handle, Int32)>(24)
      .asFunction<_Handle Function(_Handle, int)>();
  late final _createTensor =
      _at<
            _Handle Function(
              _Handle,
              _Handle,
              Size,
              Pointer<Int64>,
              Size,
              Int32,
              _Handles,
            )
          >(49)
          .asFunction<
            _Handle Function(
              _Handle,
              _Handle,
              int,
              Pointer<Int64>,
              int,
              int,
              _Handles,
            )
          >();
  late final _getTensorData = _at<_Handle Function(_Handle, _Handles)>(51)
      .asFunction<_Handle Function(_Handle, _Handles)>();
  late final _getTensorType = _at<_Handle Function(_Handle, Pointer<Int32>)>(60)
      .asFunction<_Handle Function(_Handle, Pointer<Int32>)>();
  late final _getTensorSize = _at<_Handle Function(_Handle, Pointer<Size>)>(64)
      .asFunction<_Handle Function(_Handle, Pointer<Size>)>();
  late final _getTensorShape = _at<_Handle Function(_Handle, _Handles)>(65)
      .asFunction<_Handle Function(_Handle, _Handles)>();
  late final _createCpuMemoryInfo =
      _at<_Handle Function(Int32, Int32, _Handles)>(69)
          .asFunction<_Handle Function(int, int, _Handles)>();
  late final _releaseEnv = _at<_Release>(92)
      .asFunction<void Function(_Handle)>();
  late final _releaseStatus = _at<_Release>(93)
      .asFunction<void Function(_Handle)>();
  late final _releaseMemoryInfo = _at<_Release>(94)
      .asFunction<void Function(_Handle)>();
  late final _releaseSession = _at<_Release>(95)
      .asFunction<void Function(_Handle)>();
  late final releaseValue = _at<_Release>(96)
      .asFunction<void Function(_Handle)>();
  late final _releaseTensorShape = _at<_Release>(99)
      .asFunction<void Function(_Handle)>();
  late final _releaseSessionOptions = _at<_Release>(100)
      .asFunction<void Function(_Handle)>();

  void _check(_Handle status) {
    if (status == nullptr) return;
    try {
      final message = _getErrorMessage(status).toDartString();
      throw StateError('Nemotron ONNX Runtime error: $message');
    } finally {
      _releaseStatus(status);
    }
  }

  _Handle createEnvironment(Arena arena) {
    final out = arena<_Handle>();
    final logId = 'offline-asr-nemotron'.toNativeUtf8(allocator: arena);
    _check(_createEnv(3, logId, out)); // ORT_LOGGING_LEVEL_ERROR
    return arena.using(out.value, _releaseEnv);
  }

  _Handle createSession(
    Arena arena,
    _Handle env,
    String modelPath,
    int threads,
  ) {
    final out = arena<_Handle>();
    _check(_createSessionOptions(out));
    final options = arena.using(out.value, _releaseSessionOptions);
    _check(_setIntraOpNumThreads(options, threads));
    final path = Platform.isWindows
        ? modelPath.toNativeUtf16(allocator: arena).cast<Void>()
        : modelPath.toNativeUtf8(allocator: arena).cast<Void>();
    _check(_createSession(env, path, options, out));
    return arena.using(out.value, _releaseSession);
  }

  _Handle createCpuMemoryInfo(Arena arena) {
    final out = arena<_Handle>();
    _check(
      _createCpuMemoryInfo(1, 0, out),
    ); // OrtArenaAllocator, OrtMemTypeDefault
    return arena.using(out.value, _releaseMemoryInfo);
  }

  _Handle createTensor(
    Arena arena,
    _Handle memoryInfo,
    _Handle data,
    int bytes,
    List<int> shape,
    int type,
  ) {
    final dimensions = shape.isEmpty
        ? nullptr.cast<Int64>()
        : arena<Int64>(shape.length);
    for (var i = 0; i < shape.length; i++) {
      dimensions[i] = shape[i];
    }
    final out = arena<_Handle>();
    _check(
      _createTensor(
        memoryInfo,
        data,
        bytes,
        dimensions,
        shape.length,
        type,
        out,
      ),
    );
    return arena.using(out.value, releaseValue);
  }

  void run(
    _Handle session,
    _Names inputNames,
    _Handles inputs,
    int inputCount,
    _Names outputNames,
    int outputCount,
    _Handles outputs,
  ) {
    _check(
      _run(
        session,
        nullptr,
        inputNames,
        inputs,
        inputCount,
        outputNames,
        outputCount,
        outputs,
      ),
    );
  }

  Float32List readFloatTensor(Arena arena, _Handle tensor) {
    if (tensor == nullptr) {
      throw StateError('Nemotron output tensor is missing.');
    }
    final info = arena<_Handle>();
    final size = arena<Size>();
    final type = arena<Int32>();
    final data = arena<_Handle>();
    _check(_getTensorShape(tensor, info));
    final shape = arena.using(info.value, _releaseTensorShape);
    _check(_getTensorType(shape, type));
    if (type.value != floatType) {
      throw StateError('Unexpected Nemotron tensor type.');
    }
    _check(_getTensorSize(shape, size));
    _check(_getTensorData(tensor, data));
    if (size.value == 0) return Float32List(0);
    if (data.value == nullptr) {
      throw StateError('Nemotron output tensor is empty.');
    }
    return data.value.cast<Float>().asTypedList(size.value);
  }
}
