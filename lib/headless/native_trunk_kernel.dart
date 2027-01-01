import 'dart:ffi';
import 'dart:typed_data';

import 'package:tichu/agents/nn/play_trunk.dart';

typedef _Handle = Pointer<Void>;

/// Runs a deep play net's state part in native code
/// (`kernels/trunk_kernel.c`, in the library `kernels/build_native.sh`
/// builds). It rounds otherwise than [DartTrunkRunner] (bf16 where the CPU
/// has it), so scores differ a little between machines.
class NativeTrunkKernel {
  NativeTrunkKernel._(DynamicLibrary lib)
    : _new = lib
          .lookupFunction<
            _Handle Function(Int32, Int32, Int32, Int32),
            _Handle Function(int, int, int, int)
          >('tk_trunk_new', isLeaf: true),
      _columns = lib
          .lookupFunction<
            Pointer<Float> Function(_Handle),
            Pointer<Float> Function(_Handle)
          >('tk_trunk_columns', isLeaf: true),
      _bias = lib
          .lookupFunction<
            Pointer<Float> Function(_Handle),
            Pointer<Float> Function(_Handle)
          >('tk_trunk_bias', isLeaf: true),
      _norms = lib
          .lookupFunction<
            Pointer<Float> Function(_Handle),
            Pointer<Float> Function(_Handle)
          >('tk_trunk_norms', isLeaf: true),
      _weights = lib
          .lookupFunction<
            Pointer<Float> Function(_Handle, Int32),
            Pointer<Float> Function(_Handle, int)
          >('tk_trunk_weights', isLeaf: true),
      _layerBias = lib
          .lookupFunction<
            Pointer<Float> Function(_Handle, Int32),
            Pointer<Float> Function(_Handle, int)
          >('tk_trunk_layer_bias', isLeaf: true),
      _stride = lib
          .lookupFunction<
            Int32 Function(_Handle, Int32),
            int Function(_Handle, int)
          >('tk_trunk_stride', isLeaf: true),
      _ready = lib
          .lookupFunction<Void Function(_Handle), void Function(_Handle)>(
            'tk_trunk_ready',
            isLeaf: true,
          ),
      _run = lib
          .lookupFunction<
            Void Function(_Handle, Pointer<Double>, Pointer<Double>),
            void Function(_Handle, Pointer<Double>, Pointer<Double>)
          >('tk_trunk_run', isLeaf: true),
      _alloc = lib
          .lookupFunction<_Handle Function(Int32), _Handle Function(int)>(
            'tk_alloc',
            isLeaf: true,
          );

  /// Loads the kernel library at [path].
  factory NativeTrunkKernel.open(String path) =>
      NativeTrunkKernel._(DynamicLibrary.open(path));

  final _Handle Function(int, int, int, int) _new;
  final Pointer<Float> Function(_Handle) _columns;
  final Pointer<Float> Function(_Handle) _bias;
  final Pointer<Float> Function(_Handle) _norms;
  final Pointer<Float> Function(_Handle, int) _weights;
  final Pointer<Float> Function(_Handle, int) _layerBias;
  final int Function(_Handle, int) _stride;
  final void Function(_Handle) _ready;
  final void Function(_Handle, Pointer<Double>, Pointer<Double>) _run;
  final _Handle Function(int) _alloc;

  final Map<PlayTrunk, _NativeTrunkRunner> _runners = Map.identity();

  /// A [TrunkRunnerFactory] on this kernel: one runner per trunk.
  TrunkRunner runner(PlayTrunk trunk) =>
      _runners[trunk] ??= _NativeTrunkRunner(this, trunk);
}

class _NativeTrunkRunner implements TrunkRunner {
  _NativeTrunkRunner(this._kernel, PlayTrunk trunk)
    : _handle = _kernel._new(
        trunkInputCount,
        trunk.dim,
        trunk.hidden,
        trunk.blocks,
      ) {
    final dim = trunk.dim;
    final weight = trunk.inputWeight;
    final columns = _kernel
        ._columns(_handle)
        .asTypedList(trunkInputCount * dim);
    for (var o = 0; o < dim; o++) {
      for (var i = 0; i < trunkInputCount; i++) {
        columns[i * dim + o] = weight[o * trunkInputCount + i];
      }
    }
    _kernel._bias(_handle).asTypedList(dim).setAll(0, trunk.inputBias);
    final norms = _kernel
        ._norms(_handle)
        .asTypedList((trunk.blocks + 1) * 2 * dim);
    for (var b = 0; b <= trunk.blocks; b++) {
      final (scale, bias) = trunk.norm(b);
      norms
        ..setAll(2 * b * dim, scale)
        ..setAll((2 * b + 1) * dim, bias);
    }
    for (var b = 0; b < trunk.blocks; b++) {
      for (final up in const [true, false]) {
        _copyLayer(2 * b + (up ? 0 : 1), trunk.layer(b, up: up));
      }
    }
    _kernel._ready(_handle);
    _inPtr = _kernel._alloc(trunkInputCount * 8).cast();
    _in = _inPtr.asTypedList(trunkInputCount);
    _outPtr = _kernel._alloc(dim * 8).cast();
    _out = _outPtr.asTypedList(dim);
  }

  /// Copies a layer's weights, every row padded to the kernel's stride.
  void _copyLayer(int layer, (Float64List, Float64List) weights) {
    final (weight, bias) = weights;
    final outputs = bias.length;
    final inputs = weight.length ~/ outputs;
    final stride = _kernel._stride(_handle, layer);
    final to = _kernel._weights(_handle, layer).asTypedList(outputs * stride);
    for (var o = 0; o < outputs; o++) {
      to.setRange(o * stride, o * stride + inputs, weight, o * inputs);
    }
    _kernel._layerBias(_handle, layer).asTypedList(outputs).setAll(0, bias);
  }

  final NativeTrunkKernel _kernel;
  final _Handle _handle;
  late final Pointer<Double> _inPtr;
  late final Float64List _in;
  late final Pointer<Double> _outPtr;
  late final Float64List _out;

  @override
  Float64List run(Float64List inputs) {
    _in.setAll(0, inputs);
    _kernel._run(_handle, _inPtr, _outPtr);
    return _out;
  }
}
