import 'dart:ffi';
import 'dart:typed_data';

import 'package:tichu/agents/nn/safetensors.dart';
import 'package:tichu/agents/nn/value_transformer.dart';

/// The transformer's encoder layers in native code
/// (`native_kernel/transformer_kernel.c`, in the library
/// `native_kernel/build.sh` builds) for the headless runner: float32 on the
/// CPU's widest vectors, several times the Dart layers' speed. The value
/// and play nets take [encoder] as their [TokenEncoderFactory].
///
/// Each encoder owns its native scratch buffers, so it serves one isolate.
class NativeTransformerKernel {
  NativeTransformerKernel._(DynamicLibrary lib)
    : _new = lib
          .lookupFunction<
            Pointer<Void> Function(Int32, Int32, Int32),
            Pointer<Void> Function(int, int, int)
          >('tf_new', isLeaf: true),
      _param = lib
          .lookupFunction<
            Pointer<Float> Function(Pointer<Void>, Int32, Int32),
            Pointer<Float> Function(Pointer<Void>, int, int)
          >('tf_param', isLeaf: true),
      _encode = lib
          .lookupFunction<
            Void Function(Pointer<Void>, Int32, Int32, Pointer<Double>, Int32),
            void Function(Pointer<Void>, int, int, Pointer<Double>, int)
          >('tf_encode', isLeaf: true),
      _alloc = lib
          .lookupFunction<
            Pointer<Void> Function(Int32),
            Pointer<Void> Function(int)
          >('tk_alloc', isLeaf: true);

  /// Loads the kernel library at [path].
  factory NativeTransformerKernel.open(String path) =>
      NativeTransformerKernel._(DynamicLibrary.open(path));

  final Pointer<Void> Function(int, int, int) _new;
  final Pointer<Float> Function(Pointer<Void>, int, int) _param;
  final void Function(Pointer<Void>, int, int, Pointer<Double>, int) _encode;
  final Pointer<Void> Function(int) _alloc;

  /// The encoder layers in [file] on this kernel (a [TokenEncoderFactory]).
  /// Their weights are copied into native memory, which lives as long as
  /// the process.
  TokenEncoder encoder(
    Safetensors file,
    String prefix, {
    required int dim,
    required int heads,
    required int layers,
  }) {
    final handle = _new(dim, heads, layers);
    if (handle == nullptr) {
      throw StateError('tf_new($dim, $heads, $layers) failed');
    }
    void matrix(int layer, int which, String name, int outputs, int inputs) {
      final w = file.tensor(name, [outputs, inputs]);
      // Transposed: inputs x outputs.
      final out = _param(handle, layer, which).asTypedList(outputs * inputs);
      for (var o = 0; o < outputs; o++) {
        for (var i = 0; i < inputs; i++) {
          out[i * outputs + o] = w[o * inputs + i];
        }
      }
    }

    void vector(int layer, int which, String name, int length) => _param(
      handle,
      layer,
      which,
    ).asTypedList(length).setAll(0, file.tensor(name, [length]));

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
    return _NativeEncoder(this, handle, dim);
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

class _NativeEncoder implements TokenEncoder {
  final NativeTransformerKernel _kernel;
  final Pointer<Void> _handle;
  final int _dim;
  Pointer<Double> _tokens = nullptr;
  Float64List _view = Float64List(0);

  _NativeEncoder(this._kernel, this._handle, this._dim);

  @override
  void encode(List<Float64List> x, {required bool allTokens}) =>
      encodeAll([x], allTokens: allTokens);

  @override
  void encodeAll(List<List<Float64List>> positions, {required bool allTokens}) {
    if (positions.isEmpty) return;
    final tokens = positions.first.length;
    final length = positions.length * tokens * _dim;
    if (_view.length < length) {
      // Grown to the largest batch; the old buffer is never freed, like
      // the kernel's other buffers (they stop growing after a few calls).
      _tokens = _kernel._alloc(length * 8).cast();
      _view = _tokens.asTypedList(length);
    }
    var at = 0;
    for (final x in positions) {
      if (x.length != tokens) {
        throw ArgumentError('positions of ${x.length} and $tokens tokens');
      }
      for (final token in x) {
        _view.setAll(at, token);
        at += _dim;
      }
    }
    _kernel._encode(
      _handle,
      positions.length,
      tokens,
      _tokens,
      allTokens ? 1 : 0,
    );
    at = 0;
    for (final x in positions) {
      for (final token in x) {
        token.setAll(0, Float64List.sublistView(_view, at, at + _dim));
        at += _dim;
      }
    }
  }
}
