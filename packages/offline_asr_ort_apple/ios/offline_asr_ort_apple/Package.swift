// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "offline_asr_ort_apple",
    platforms: [.iOS("15.1")],
    products: [
        .library(name: "offline-asr-ort-apple", targets: ["offline_asr_ort_apple"])
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework")
    ],
    targets: [
        .binaryTarget(name: "onnxruntime", path: "onnxruntime.xcframework"),
        .target(
            name: "offline_asr_ort_apple",
            dependencies: [
                .product(name: "FlutterFramework", package: "FlutterFramework"),
                "onnxruntime"
            ],
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedFramework("CoreML")
            ]
        )
    ]
)
