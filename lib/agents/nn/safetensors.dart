import 'dart:convert';
import 'dart:typed_data';

/// A safetensors file (https://huggingface.co/docs/safetensors) of float32
/// tensors, read into float64 for Dart's arithmetic: 8 bytes of
/// little-endian header length, the JSON header (tensor dtype, shape and
/// data offsets, plus string `__metadata__`), then the raw data.
class Safetensors {
  final Map<String, Float64List> _tensors;
  final Map<String, List<int>> _shapes;

  /// The writer's string metadata (`__metadata__`).
  final Map<String, String> metadata;

  Safetensors._(this._tensors, this._shapes, this.metadata);

  factory Safetensors.parse(Uint8List bytes) {
    // The length as two uint32 halves: dart2js (the web build) has no
    // 64-bit accessors.
    final length = ByteData.sublistView(bytes, 0, 8);
    final headerLength =
        length.getUint32(0, Endian.little) +
        length.getUint32(4, Endian.little) * 0x100000000;
    final header = jsonDecode(
      utf8.decode(bytes.sublist(8, 8 + headerLength)),
    ) as Map<String, dynamic>;
    final start = 8 + headerLength;
    final tensors = <String, Float64List>{};
    final shapes = <String, List<int>>{};
    final metadata = <String, String>{};
    for (final MapEntry(:key, :value) in header.entries) {
      final entry = value as Map<String, dynamic>;
      if (key == '__metadata__') {
        metadata.addAll(entry.cast<String, String>());
        continue;
      }
      if (entry['dtype'] != 'F32') {
        throw FormatException('$key: ${entry['dtype']}, expected F32');
      }
      final offsets = (entry['data_offsets'] as List).cast<int>();
      // A copy: the data need not be 4-byte aligned in [bytes].
      final raw = Uint8List.fromList(
        bytes.sublist(start + offsets[0], start + offsets[1]),
      );
      final floats = Float32List.view(raw.buffer);
      final out = Float64List(floats.length);
      for (var i = 0; i < floats.length; i++) {
        out[i] = floats[i];
      }
      tensors[key] = out;
      shapes[key] = (entry['shape'] as List).cast<int>();
    }
    return Safetensors._(tensors, shapes, metadata);
  }

  /// The tensor [name], flat (row-major), checked to have [shape].
  Float64List tensor(String name, List<int> shape) {
    final have = _shapes[name];
    if (have == null) throw FormatException('missing tensor $name');
    if (have.length != shape.length ||
        [for (var i = 0; i < shape.length; i++) have[i] == shape[i]]
            .contains(false)) {
      throw FormatException('$name has shape $have, expected $shape');
    }
    return _tensors[name]!;
  }

  /// The metadata entry [key]; a [FormatException] when it is missing.
  String meta(String key) =>
      metadata[key] ?? (throw FormatException('missing metadata $key'));
}
