import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:tichu/agents/nn/safetensors.dart';
import 'package:tichu/agents/nn/value_transformer.dart';

/// How the native encoder multiplies its matrices (transformer_kernel.c
/// `tf_set_mode`; the index is its mode).
enum TransformerPrecision {
  /// Float32 with fused multiply-adds, on AVX-512 where the CPU has it.
  fp32,

  /// Matrices and their inputs rounded to bf16, products on the AMX tiles
  /// with float32 sums (Intel Sapphire Rapids and later, Linux).
  bf16,
}

/// The transformer's encoder layers in native code
/// (`native_kernel/transformer_kernel.c`, in the library
/// `native_kernel/build.sh` builds) for the headless runner: float32 on the
/// CPU's widest vectors (or bf16 on its AMX tiles, [precision]), several
/// times the Dart layers' speed. The value and play nets take [encoder] as
/// their [TokenEncoderFactory].
///
/// Each encoder owns its native scratch buffers, so it serves one isolate.
class NativeTransformerKernel {
  NativeTransformerKernel._(DynamicLibrary lib, this.precision)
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
      _supports = lib.lookupFunction<Int32 Function(Int32), int Function(int)>(
        'tf_supports',
        isLeaf: true,
      ),
      _setMode = lib
          .lookupFunction<
            Int32 Function(Pointer<Void>, Int32),
            int Function(Pointer<Void>, int)
          >('tf_set_mode', isLeaf: true),
      _alloc = lib
          .lookupFunction<
            Pointer<Void> Function(Int32),
            Pointer<Void> Function(int)
          >('tk_alloc', isLeaf: true);

  /// Loads the kernel library at [path].
  factory NativeTransformerKernel.open(
    String path, {
    TransformerPrecision precision = TransformerPrecision.fp32,
  }) => NativeTransformerKernel._(DynamicLibrary.open(path), precision);

  /// The arithmetic of every [encoder].
  final TransformerPrecision precision;

  final Pointer<Void> Function(int, int, int) _new;
  final Pointer<Float> Function(Pointer<Void>, int, int) _param;
  final void Function(Pointer<Void>, int, int, Pointer<Double>, int) _encode;
  final int Function(int) _supports;
  final int Function(Pointer<Void>, int) _setMode;

  /// Whether this CPU, OS and library build can run [precision].
  bool supports(TransformerPrecision precision) =>
      _supports(precision.index) == 1;
  final Pointer<Void> Function(int) _alloc;

  /// The encoder layers in [file] on this kernel (a [TokenEncoderFactory]).
  /// Their weights are copied into native memory, which lives as long as
  /// the process. [precision] must be [supports]ed, and [TransformerPrecision.bf16]
  /// needs a [dim] that is a multiple of 32.
  TokenEncoder encoder(
    Safetensors file,
    String prefix, {
    required int dim,
    required int heads,
    required int layers,
  }) {
    if (precision == TransformerPrecision.bf16 && dim % 32 != 0) {
      throw ArgumentError.value(
        dim,
        'dim',
        'bf16 (--native-bf16) needs a multiple of 32',
      );
    }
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
    if (_setMode(handle, precision.index) != 1) {
      throw StateError('tf_set_mode($precision) failed (dim $dim)');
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
      // Doubled until the largest batch fits: the old buffer is never
      // freed (tk_alloc has no free), so it is replaced only a few times.
      var size = max(_view.length, 1);
      while (size < length) {
        size *= 2;
      }
      _tokens = _kernel._alloc(size * 8).cast();
      _view = _tokens.asTypedList(size);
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
