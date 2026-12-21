import 'dart:convert';
import 'dart:typed_data';

/// A safetensors file of an MLP with the given float32 weights (row-major
/// (out, in)), biases and [metadata], as `rl/common/qnet.py` exports it.
Uint8List mlpSafetensors(
  List<int> sizes,
  List<Float32List> weights,
  List<Float32List> biases, {
  Map<String, String> metadata = const {},
}) {
  final header = <String, Object>{
    '__metadata__': {'layer_sizes': jsonEncode(sizes), ...metadata},
  };
  final data = BytesBuilder();
  for (var l = 0; l < weights.length; l++) {
    for (final (name, t, shape) in [
      ('weight', weights[l], [sizes[l + 1], sizes[l]]),
      ('bias', biases[l], [sizes[l + 1]]),
    ]) {
      final start = data.length;
      data.add(t.buffer.asUint8List());
      header['layer.$l.$name'] = {
        'dtype': 'F32',
        'shape': shape,
        'data_offsets': [start, data.length],
      };
    }
  }
  final json = utf8.encode(jsonEncode(header));
  final len = ByteData(8)..setUint64(0, json.length, Endian.little);
  return (BytesBuilder()
        ..add(len.buffer.asUint8List())
        ..add(json)
        ..add(data.takeBytes()))
      .takeBytes();
}
