import 'dart:js_interop';
import 'dart:typed_data';

import 'package:tichu/agents/nn/safetensors.dart';
import 'package:tichu/agents/nn/transformer_kernel_params.dart';
import 'package:tichu/agents/nn/value_transformer.dart';

@JS('WebAssembly.validate')
external bool _validate(JSUint8Array bytes);

@JS('fetch')
external JSPromise<_Response> _fetch(String url);

extension type _Response(JSObject _) implements JSObject {
  external bool get ok;
  external JSPromise<JSArrayBuffer> arrayBuffer();
}

/// The kernel build (`kernels/build_web.sh`).
const _kernelFile = 'transformer_kernel.wasm';

Future<Uint8List?> fetchWasmTransformerKernel() async {
  // A failed request (offline) counts as missing: the Dart encoder works.
  final response = await _fetch(_kernelFile).toDart
      .then<_Response?>((r) => r, onError: (Object _) => null);
  if (response == null || !response.ok) return null;
  final bytes = (await response.arrayBuffer().toDart).toDart.asUint8List();
  // False where the browser lacks wasm SIMD.
  return _validate(bytes.toJS) ? bytes : null;
}

@JS('WebAssembly.instantiate')
external JSPromise<_Instantiated> _instantiate(
  JSUint8Array bytes,
  JSObject imports,
);

extension type _Instantiated(JSObject _) implements JSObject {
  external _Instance get instance;
}

extension type _Instance(JSObject _) implements JSObject {
  external _Exports get exports;
}

extension type _Memory(JSObject _) implements JSObject {
  external JSArrayBuffer get buffer;
}

extension type _Exports(JSObject _) implements JSObject {
  external _Memory get memory;
  @JS('tf_new')
  external int tfNew(int dim, int heads, int layers);
  @JS('tf_param')
  external int tfParam(int net, int layer, int which);
  @JS('tf_set_mode')
  external int tfSetMode(int net, int mode);
  @JS('tf_encode')
  external void tfEncode(int net, int batch, int tokens, int x, int allTokens);
  @JS('tk_alloc')
  external int tkAlloc(int bytes);
}

Future<TokenEncoderFactory> loadWasmTransformerEncoder(Uint8List kernel) async {
  final instantiated = await _instantiate(kernel.toJS, JSObject()).toDart;
  return _Kernel(instantiated.instance.exports).encoder;
}

/// One wasm instance; an encoder per net built on it. Its memory grows
/// (a new buffer) when a net or a larger batch allocates, so views are
/// taken after every call that may allocate.
class _Kernel {
  _Kernel(this._exports);

  final _Exports _exports;

  JSArrayBuffer get _buffer => _exports.memory.buffer;

  TokenEncoder encoder(
    Safetensors file,
    String prefix, {
    required int dim,
    required int heads,
    required int layers,
  }) {
    final net = _exports.tfNew(dim, heads, layers);
    if (net == 0) throw StateError('tf_new($dim, $heads, $layers) failed');
    fillTransformerKernelParams(
      file,
      prefix,
      dim: dim,
      layers: layers,
      param: (layer, which, length) => _buffer.toDart.asFloat32List(
        _exports.tfParam(net, layer, which),
        length,
      ),
    );
    // MODE_FP32 (the only mode outside x86 with AMX).
    if (_exports.tfSetMode(net, 0) != 1) {
      throw StateError('tf_set_mode failed (dim $dim)');
    }
    return _WasmEncoder(this, net, dim);
  }
}

class _WasmEncoder implements TokenEncoder {
  _WasmEncoder(this._kernel, this._net, this._dim);

  final _Kernel _kernel;
  final int _net;
  final int _dim;

  /// The tokens' buffer in wasm memory (byte address) and its doubles.
  int _tokens = 0;
  int _capacity = 0;

  @override
  void encode(List<Float64List> x, {required bool allTokens}) =>
      encodeAll([x], allTokens: allTokens);

  @override
  void encodeAll(List<List<Float64List>> positions, {required bool allTokens}) {
    if (positions.isEmpty) return;
    final exports = _kernel._exports;
    final tokens = positions.first.length;
    final length = positions.length * tokens * _dim;
    if (_capacity < length) {
      // Doubled until the largest batch fits: the bump allocator never
      // frees, so the buffer is replaced only a few times.
      var size = _capacity < 1 ? 1 : _capacity;
      while (size < length) {
        size *= 2;
      }
      _tokens = exports.tkAlloc(size * 8);
      if (_tokens == 0) throw StateError('tk_alloc(${size * 8}) failed');
      _capacity = size;
    }
    var view = _kernel._buffer.toDart.asFloat64List(_tokens, length);
    var at = 0;
    for (final x in positions) {
      if (x.length != tokens) {
        throw ArgumentError('positions of ${x.length} and $tokens tokens');
      }
      for (final token in x) {
        view.setAll(at, token);
        at += _dim;
      }
    }
    exports.tfEncode(
      _net,
      positions.length,
      tokens,
      _tokens,
      allTokens ? 1 : 0,
    );
    // tf_encode may have grown the memory (its scratch): a new buffer.
    view = _kernel._buffer.toDart.asFloat64List(_tokens, length);
    at = 0;
    for (final x in positions) {
      for (final token in x) {
        token.setAll(0, Float64List.sublistView(view, at, at + _dim));
        at += _dim;
      }
    }
  }
}
