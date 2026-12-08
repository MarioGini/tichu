import 'dart:typed_data';

import 'package:tichu/agents/nn/safetensors.dart';

/// Copies the encoder layers in [file] (tensors
/// `${prefix}encoder.layers.N.*`) into the buffers of a transformer kernel
/// (`native_kernel/transformer_kernel.c`, natively and as wasm): [param]
/// returns the float32 buffer of `tf_param(layer, which)` with `length`
/// floats. Matrices go in transposed (inputs x outputs).
void fillTransformerKernelParams(
  Safetensors file,
  String prefix, {
  required int dim,
  required int layers,
  required Float32List Function(int layer, int which, int length) param,
}) {
  void matrix(int layer, int which, String name, int outputs, int inputs) {
    final w = file.tensor(name, [outputs, inputs]);
    final out = param(layer, which, outputs * inputs);
    for (var o = 0; o < outputs; o++) {
      for (var i = 0; i < inputs; i++) {
        out[i * outputs + o] = w[o * inputs + i];
      }
    }
  }

  void vector(int layer, int which, String name, int length) =>
      param(layer, which, length).setAll(0, file.tensor(name, [length]));

  for (var l = 0; l < layers; l++) {
    final at = '${prefix}encoder.layers.$l';
    vector(l, _norm1W, '$at.norm1.weight', dim);
    vector(l, _norm1B, '$at.norm1.bias', dim);
    matrix(l, _qkvW, '$at.self_attn.in_proj_weight', 3 * dim, dim);
    vector(l, _qkvB, '$at.self_attn.in_proj_bias', 3 * dim);
    matrix(l, _outW, '$at.self_attn.out_proj.weight', dim, dim);
    vector(l, _outB, '$at.self_attn.out_proj.bias', dim);
    vector(l, _norm2W, '$at.norm2.weight', dim);
    vector(l, _norm2B, '$at.norm2.bias', dim);
    matrix(l, _upW, '$at.linear1.weight', 2 * dim, dim);
    vector(l, _upB, '$at.linear1.bias', 2 * dim);
    matrix(l, _downW, '$at.linear2.weight', dim, 2 * dim);
    vector(l, _downB, '$at.linear2.bias', dim);
  }
}

// tf_param's `which` (transformer_kernel.c PARAMS).
const _norm1W = 0;
const _norm1B = 1;
const _qkvW = 2;
const _qkvB = 3;
const _outW = 4;
const _outB = 5;
const _norm2W = 6;
const _norm2B = 7;
const _upW = 8;
const _upB = 9;
const _downW = 10;
const _downB = 11;
