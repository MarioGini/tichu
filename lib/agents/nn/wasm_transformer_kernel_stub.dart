import 'dart:typed_data';

import 'package:tichu/agents/nn/value_transformer.dart';

/// Native builds encode in Dart (float32 SIMD) or the native kernel.
Future<Uint8List?> fetchWasmTransformerKernel() async => null;

Future<TokenEncoderFactory> loadWasmTransformerEncoder(Uint8List kernel) =>
    throw UnsupportedError('The wasm kernel runs only on the web.');
