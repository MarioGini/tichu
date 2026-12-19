import 'dart:js_interop';
import 'dart:typed_data';

import 'package:tichu/agents/nn/mlp.dart';

@JS('WebAssembly.validate')
external bool _validate(JSUint8Array bytes);

@JS('fetch')
external JSPromise<_Response> _fetch(String url);

extension type _Response(JSObject _) implements JSObject {
  external bool get ok;
  external JSPromise<JSArrayBuffer> arrayBuffer();
}

/// Kernel builds, preferred first (`kernels/build_web.sh`).
const _kernelFiles = ['mlp_kernel_relaxed.wasm', 'mlp_kernel.wasm'];

Future<Uint8List?> fetchWasmKernel() async {
  for (final file in _kernelFiles) {
    // A failed request (offline) counts as missing: the Dart scorer works.
    final response = await _fetch(file).toDart
        .then<_Response?>((r) => r, onError: (Object _) => null);
    if (response == null || !response.ok) continue;
    final bytes = (await response.arrayBuffer().toDart).toDart.asUint8List();
    // False where the browser lacks (relaxed) wasm SIMD.
    if (_validate(bytes.toJS)) return bytes;
  }
  return null;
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
  @JS('tk_alloc')
  external int alloc(int bytes);
  @JS('tk_net_new')
  external int netNew(int layers, int sizes);
  @JS('tk_net_weights')
  external int netWeights(int net, int layer);
  @JS('tk_net_bias')
  external int netBias(int net, int layer);
  @JS('tk_set_prefix')
  external void setPrefix(int net, int prefix, int prefixLength, int base);
  @JS('tk_score_all')
  external void scoreAll(
    int net,
    int base,
    int prefixLength,
    int suffixes,
    int suffixLength,
    int count,
    int out,
  );
}

Future<PrefixScorerFactory> loadWasmScorer(Uint8List kernel) async {
  final instantiated = await _instantiate(kernel.toJS, JSObject()).toDart;
  return _Kernel(instantiated.instance.exports).scorer;
}

/// One wasm instance; one kernel net per [Mlp] (the bots built from a
/// config share their nets), as `NativeMlpKernel` in the headless runner.
class _Kernel {
  _Kernel(this._exports);

  final _Exports _exports;
  final Map<Mlp, int> _nets = Map.identity();
  final Map<Mlp, Map<int, _WasmPrefixScorer>> _scorers = Map.identity();

  /// Float64 view of the wasm memory; replaced when an allocation grows it.
  late Float64List heap = _view();

  Float64List _view() => _exports.memory.buffer.toDart.asFloat64List();

  /// One scorer per net and prefix length, shared by every strategy that
  /// asks: searches build fresh bots for each rollout, and the kernel never
  /// frees memory. Setting a prefix and scoring after it run synchronously.
  PrefixScorer scorer(Mlp net, int prefixLength) =>
      (_scorers[net] ??= {})[prefixLength] ??= _WasmPrefixScorer(
        this,
        _nets[net] ??= _load(net),
        net,
        prefixLength,
      );

  /// The byte address of [bytes] of wasm memory, never freed.
  int allocate(int bytes) {
    final address = _exports.alloc(bytes);
    if (address == 0) throw StateError('tk_alloc($bytes) failed');
    heap = _view();
    return address;
  }

  int _load(Mlp net) {
    final sizes = allocate(net.layerSizes.length * 4);
    _exports.memory.buffer.toDart
        .asInt32List(sizes, net.layerSizes.length)
        .setAll(0, net.layerSizes);
    final id = _exports.netNew(net.numLayers, sizes);
    if (id == 0) {
      throw StateError('tk_net_new failed for layers ${net.layerSizes}');
    }
    // tk_net_new may have grown the memory (a new buffer).
    heap = _view();
    final floats = _exports.memory.buffer.toDart.asFloat32List();
    for (var l = 0; l < net.numLayers; l++) {
      floats
        ..setAll(_exports.netWeights(id, l) ~/ 4, net.simdWeightLayout(l))
        ..setAll(_exports.netBias(id, l) ~/ 4, net.simdBiasLayout(l));
    }
    return id;
  }
}

/// [PrefixScorer] on the kernel, with its prefix's contribution and its
/// buffers in wasm memory.
class _WasmPrefixScorer implements PrefixScorer {
  _WasmPrefixScorer(this._kernel, this._net, Mlp net, this.prefixLength)
    : suffixLength = net.inputSize - prefixLength,
      _base = _kernel.allocate(net.simdBiasLayout(0).length * 4),
      _prefix = _kernel.allocate(prefixLength * 8) {
    _grow(32);
  }

  final _Kernel _kernel;
  final int _net;
  final int prefixLength;
  final int suffixLength;

  /// Byte addresses: layer 0 of the prefix, the inputs and the scores.
  final int _base;
  final int _prefix;
  var _suffixes = 0;
  var _out = 0;
  var _capacity = 0;

  void _grow(int count) {
    _capacity = count;
    _suffixes = _kernel.allocate(count * suffixLength * 8);
    _out = _kernel.allocate(count * 8);
  }

  void _score(int count) => _kernel._exports.scoreAll(
    _net,
    _base,
    prefixLength,
    _suffixes,
    suffixLength,
    count,
    _out,
  );

  @override
  void setPrefix(List<double> prefix) {
    final at = _prefix ~/ 8;
    _kernel.heap.setRange(at, at + prefixLength, prefix);
    _kernel._exports.setPrefix(_net, _prefix, prefixLength, _base);
  }

  @override
  double score(List<double> suffix, [int offset = 0]) {
    final at = _suffixes ~/ 8;
    _kernel.heap.setRange(at, at + suffixLength, suffix, offset);
    _score(1);
    return _kernel.heap[_out ~/ 8];
  }

  @override
  void scoreAll(Float64List suffixes, int count, Float64List out) {
    if (count > _capacity) _grow(count * 2);
    final at = _suffixes ~/ 8;
    _kernel.heap.setRange(at, at + count * suffixLength, suffixes);
    _score(count);
    out.setRange(0, count, _kernel.heap, _out ~/ 8);
  }
}
