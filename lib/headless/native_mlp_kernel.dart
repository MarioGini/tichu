import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:tichu/agents/nn/mlp.dart';

/// The play net's prefix scorer in native code (`native_kernel/mlp_kernel.c`,
/// built by `native_kernel/build.sh`) for the headless runner: the same
/// sums as [MlpSimdPrefixScorer], bit for bit, on the CPU's widest vectors.
///
/// One kernel net per [Mlp] (the bots built from one config share their
/// nets). The kernel's scratch buffers belong to its nets, so one
/// [NativeMlpKernel] serves one isolate.
class NativeMlpKernel {
  NativeMlpKernel._(DynamicLibrary lib)
    : _netNew = lib
          .lookupFunction<
            Pointer<Void> Function(Int32, Pointer<Int32>),
            Pointer<Void> Function(int, Pointer<Int32>)
          >('tk_net_new', isLeaf: true),
      _alloc = lib
          .lookupFunction<
            Pointer<Void> Function(Int32),
            Pointer<Void> Function(int)
          >('tk_alloc', isLeaf: true),
      _netWeights = lib
          .lookupFunction<
            Pointer<Float> Function(Pointer<Void>, Int32),
            Pointer<Float> Function(Pointer<Void>, int)
          >('tk_net_weights', isLeaf: true),
      _netBias = lib
          .lookupFunction<
            Pointer<Float> Function(Pointer<Void>, Int32),
            Pointer<Float> Function(Pointer<Void>, int)
          >('tk_net_bias', isLeaf: true),
      _setPrefix = lib
          .lookupFunction<
            Void Function(
              Pointer<Void>,
              Pointer<Double>,
              Int32,
              Pointer<Float>,
            ),
            void Function(Pointer<Void>, Pointer<Double>, int, Pointer<Float>)
          >('tk_set_prefix', isLeaf: true),
      _scoreAll = lib
          .lookupFunction<
            Void Function(
              Pointer<Void>,
              Pointer<Float>,
              Int32,
              Pointer<Double>,
              Int32,
              Int32,
              Pointer<Double>,
            ),
            void Function(
              Pointer<Void>,
              Pointer<Float>,
              int,
              Pointer<Double>,
              int,
              int,
              Pointer<Double>,
            )
          >('tk_score_all', isLeaf: true),
      _net64New = lib
          .lookupFunction<
            Pointer<Void> Function(Int32, Pointer<Int32>),
            Pointer<Void> Function(int, Pointer<Int32>)
          >('tk_net64_new', isLeaf: true),
      _net64Weights = lib
          .lookupFunction<
            Pointer<Double> Function(Pointer<Void>, Int32),
            Pointer<Double> Function(Pointer<Void>, int)
          >('tk_net64_weights', isLeaf: true),
      _net64Bias = lib
          .lookupFunction<
            Pointer<Double> Function(Pointer<Void>, Int32),
            Pointer<Double> Function(Pointer<Void>, int)
          >('tk_net64_bias', isLeaf: true),
      _columnsScore = lib
          .lookupFunction<
            Void Function(
              Pointer<Void>,
              Pointer<Double>,
              Pointer<Int32>,
              Int32,
              Int32,
              Pointer<Double>,
            ),
            void Function(
              Pointer<Void>,
              Pointer<Double>,
              Pointer<Int32>,
              int,
              int,
              Pointer<Double>,
            )
          >('tk_columns_score', isLeaf: true);

  /// Loads the kernel library at [path].
  factory NativeMlpKernel.open(String path) =>
      NativeMlpKernel._(DynamicLibrary.open(path));

  final Pointer<Void> Function(int, Pointer<Int32>) _netNew;
  final Pointer<Void> Function(int) _alloc;
  final Pointer<Float> Function(Pointer<Void>, int) _netWeights;
  final Pointer<Float> Function(Pointer<Void>, int) _netBias;
  final void Function(Pointer<Void>, Pointer<Double>, int, Pointer<Float>)
  _setPrefix;
  final void Function(
    Pointer<Void>,
    Pointer<Float>,
    int,
    Pointer<Double>,
    int,
    int,
    Pointer<Double>,
  )
  _scoreAll;

  final Pointer<Void> Function(int, Pointer<Int32>) _net64New;
  final Pointer<Double> Function(Pointer<Void>, int) _net64Weights;
  final Pointer<Double> Function(Pointer<Void>, int) _net64Bias;
  final void Function(
    Pointer<Void>,
    Pointer<Double>,
    Pointer<Int32>,
    int,
    int,
    Pointer<Double>,
  )
  _columnsScore;

  final Map<Mlp, Pointer<Void>> _nets = Map.identity();
  final Map<Mlp, _NativeColumnScorer> _columnScorers = Map.identity();

  /// A [ColumnScorerFactory] on this kernel (float64, the same sums as
  /// [MlpColumnScorer]). One scorer per net: its buffers are reused.
  ColumnScorer columnScorer(Mlp net) =>
      _columnScorers[net] ??= _NativeColumnScorer(this, net);

  final Map<Mlp, Map<int, _NativePrefixScorer>> _prefixScorers =
      Map.identity();

  /// A [PrefixScorerFactory] on this kernel. One scorer per net and prefix
  /// length, shared by every strategy that asks (searches build fresh bots
  /// for each rollout, and native memory is never freed): a scorer holds
  /// no state between calls, since [PrefixScorer.setPrefix] and the
  /// scoring after it run synchronously.
  PrefixScorer scorer(Mlp net, int prefixLength) {
    if (prefixLength < 0 || prefixLength > net.inputSize) {
      throw ArgumentError.value(prefixLength, 'prefixLength');
    }
    return (_prefixScorers[net] ??= {})[prefixLength] ??= _NativePrefixScorer(
      this,
      _nets[net] ??= _load(net),
      net,
      prefixLength,
    );
  }

  /// Native memory, never freed (scorers and nets live as long as the
  /// process).
  Pointer<Void> _allocate(int bytes) {
    final p = _alloc(bytes);
    if (p == nullptr) throw StateError('tk_alloc($bytes) failed');
    return p;
  }

  Pointer<Void> _load(Mlp net) {
    final sizes = _allocate(net.layerSizes.length * 4).cast<Int32>();
    sizes.asTypedList(net.layerSizes.length).setAll(0, net.layerSizes);
    final handle = _netNew(net.numLayers, sizes);
    if (handle == nullptr) {
      throw StateError('tk_net_new failed for layers ${net.layerSizes}');
    }
    for (var l = 0; l < net.numLayers; l++) {
      final w = net.simdWeightLayout(l);
      _netWeights(handle, l).asTypedList(w.length).setAll(0, w);
      final b = net.simdBiasLayout(l);
      _netBias(handle, l).asTypedList(b.length).setAll(0, b);
    }
    return handle;
  }
}

class _NativePrefixScorer implements PrefixScorer {
  _NativePrefixScorer(this._kernel, this._handle, Mlp net, this.prefixLength)
    : suffixLength = net.inputSize - prefixLength {
    _base = _kernel._allocate(net.simdBiasLayout(0).length * 4).cast();
    _prefixPtr = _kernel._allocate(prefixLength * 8).cast();
    _prefix = _prefixPtr.asTypedList(prefixLength);
    _grow(32);
  }

  final NativeMlpKernel _kernel;
  final Pointer<Void> _handle;
  final int prefixLength;
  final int suffixLength;

  /// Layer-0 contribution of this scorer's prefix (padded outputs).
  late final Pointer<Float> _base;

  /// Native copies of the inputs and the scores (views of native memory).
  late final Pointer<Double> _prefixPtr;
  late final Float64List _prefix;
  late Pointer<Double> _suffixPtr;
  late Float64List _suffixes;
  late Pointer<Double> _outPtr;
  late Float64List _out;
  var _capacity = 0;

  void _grow(int count) {
    _capacity = count;
    _suffixPtr = _kernel._allocate(count * suffixLength * 8).cast();
    _suffixes = _suffixPtr.asTypedList(count * suffixLength);
    _outPtr = _kernel._allocate(count * 8).cast();
    _out = _outPtr.asTypedList(count);
  }

  @override
  void setPrefix(List<double> prefix) {
    _prefix.setRange(0, prefixLength, prefix);
    _kernel._setPrefix(_handle, _prefixPtr, prefixLength, _base);
  }

  @override
  double score(List<double> suffix, [int offset = 0]) {
    _suffixes.setRange(0, suffixLength, suffix, offset);
    _kernel._scoreAll(
      _handle,
      _base,
      prefixLength,
      _suffixPtr,
      suffixLength,
      1,
      _outPtr,
    );
    return _out[0];
  }

  @override
  void scoreAll(Float64List suffixes, int count, Float64List out) {
    if (count > _capacity) _grow(count * 2);
    _suffixes.setRange(0, count * suffixLength, suffixes);
    _kernel._scoreAll(
      _handle,
      _base,
      prefixLength,
      _suffixPtr,
      suffixLength,
      count,
      _outPtr,
    );
    out.setRange(0, count, _out);
  }
}

class _NativeColumnScorer implements ColumnScorer {
  _NativeColumnScorer(this._kernel, Mlp net) : _hidden = net.layerSizes[1] {
    final sizes = _kernel._allocate(net.layerSizes.length * 4).cast<Int32>();
    sizes.asTypedList(net.layerSizes.length).setAll(0, net.layerSizes);
    _handle = _kernel._net64New(net.numLayers, sizes);
    if (_handle == nullptr) {
      throw StateError('tk_net64_new failed for layers ${net.layerSizes}');
    }
    for (var l = 0; l < net.numLayers; l++) {
      final w = net.columnMajorWeights(l);
      _kernel._net64Weights(_handle, l).asTypedList(w.length).setAll(0, w);
      final b = net.bias(l);
      _kernel._net64Bias(_handle, l).asTypedList(b.length).setAll(0, b);
    }
    _prePtr = _kernel._allocate(_hidden * 8).cast();
    _pre = _prePtr.asTypedList(_hidden);
    _grow(256);
  }

  final NativeMlpKernel _kernel;
  final int _hidden;
  late final Pointer<Void> _handle;
  late final Pointer<Double> _prePtr;
  late final Float64List _pre;
  late Pointer<Int32> _columnsPtr;
  late Int32List _columns;
  late Pointer<Double> _outPtr;
  late Float64List _out;
  var _capacity = 0;

  void _grow(int values) {
    _capacity = values;
    _columnsPtr = _kernel._allocate(values * 4).cast();
    _columns = _columnsPtr.asTypedList(values);
    _outPtr = _kernel._allocate(values * 8).cast();
    _out = _outPtr.asTypedList(values);
  }

  @override
  void scoreColumns(
    Float64List pre,
    Int32List columns,
    int perCandidate,
    int count,
    Float64List out,
  ) {
    final n = count * perCandidate;
    if (n > _capacity || count > _capacity) _grow(max(n, count) * 2);
    _pre.setRange(0, _hidden, pre);
    _columns.setRange(0, n, columns);
    _kernel._columnsScore(
      _handle,
      _prePtr,
      _columnsPtr,
      perCandidate,
      count,
      _outPtr,
    );
    out.setRange(0, count, _out);
  }
}
