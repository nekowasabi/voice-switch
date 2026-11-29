// swift-tools-version: 5.9

// Copyright (c) Microsoft Corporation. All rights reserved.
// Licensed under the MIT License.
//
// Vendored from github.com/microsoft/onnxruntime-swift-package-manager at b7fb7f7 ("Update ORT to 1.24.2").
// Why: that repository and download.onnxruntime.ai stopped serving (2026-11-29), so a fresh checkout could not build.
// Changes from upstream: only the onnxruntime product is kept (no extensions, no tests), and the binary comes from
// voice-switch's own release with the checksum upstream pinned.

import PackageDescription

let package = Package(
    name: "onnxruntime",
    platforms: [.iOS(.v15), .macOS(.v14)],
    products: [
        .library(name: "onnxruntime", type: .static, targets: ["OnnxRuntimeBindings"]),
    ],
    targets: [
        .target(name: "OnnxRuntimeBindings",
                dependencies: ["onnxruntime"],
                path: "objectivec",
                exclude: ["ort_checkpoint.mm",
                          "ort_checkpoint_internal.h",
                          "ort_training_session_internal.h",
                          "ort_training_session.mm",
                          "include/ort_checkpoint.h",
                          "include/ort_training_session.h",
                          "include/onnxruntime_training.h"],
                cxxSettings: [.define("SPM_BUILD")]),
        .binaryTarget(name: "onnxruntime",
                      url: "https://github.com/nekowasabi/voice-switch/releases/download/deps-onnxruntime-c-1.24.2/pod-archive-onnxruntime-c-1.24.2.zip",
                      // Same SHA256 as upstream's https://download.onnxruntime.ai/pod-archive-onnxruntime-c-1.24.2.zip
                      checksum: "f7100a992d2a8135168c8afd831e6a58b465349101982aa58b3e11d36e600b54"),
    ],
    cxxLanguageStandard: .cxx17
)
