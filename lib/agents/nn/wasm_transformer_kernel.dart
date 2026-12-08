import 'dart:typed_data';

import 'package:tichu/agents/nn/value_transformer.dart';
import 'package:tichu/agents/nn/wasm_transformer_kernel_stub.dart'
    if (dart.library.js_interop) 'package:tichu/agents/nn/wasm_transformer_kernel_web.dart'
    as impl;

/// The transformer's wasm SIMD kernel as the web app serves it
/// (`web/transformer_kernel.wasm`: `native_kernel/transformer_kernel.c`
/// built by `web_kernel/build.sh`). Null natively, when the files were not built, or in browsers without
/// wasm SIMD (the encoder then runs in Dart).
Future<Uint8List?> fetchWasmTransformerKernel() =>
    impl.fetchWasmTransformerKernel();

/// The encoder layers on [kernel] (bytes from [fetchWasmTransformerKernel])
/// as a [TokenEncoderFactory]: float32 on wasm SIMD, where dart2js runs
/// float64 (`dartTokenEncoder`).
Future<TokenEncoderFactory> loadWasmTransformerEncoder(Uint8List kernel) =>
    impl.loadWasmTransformerEncoder(kernel);
