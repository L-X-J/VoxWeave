# iOS ONNX Runtime bridge

Run `python3 tool/prepare_apple_ort.py` from the `offline_asr_module` directory before building the iOS example or an iOS host app. The script extracts the device and simulator XCFramework from Microsoft's [ONNX Runtime 1.28.0 NuGet package](https://www.nuget.org/packages/Microsoft.ML.OnnxRuntime/1.28.0) and checks both archive hashes.

| Artifact | SHA-256 |
| --- | --- |
| Microsoft.ML.OnnxRuntime 1.28.0 NuGet package | `769d1d3ea8ab6cd69f737c9dd4d4462aa4ad0ccfa106eaf506efc40d7bead5db` |
| iOS XCFramework ZIP inside the package | `0299c13fb655fe8a23ad752fa049f78d6b983d905b101ba125fd2ccd4b69304d` |

The framework requires iOS 15.1 or newer. The build bundles the framework on iOS, so inference uses it offline. Android and Linux reuse the ONNX Runtime library already distributed with sherpa-onnx.
