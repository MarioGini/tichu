import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

/// A safetensors file (https://huggingface.co/docs/safetensors) of float32
/// or float16 tensors, read into float64 for Dart's arithmetic: 8 bytes of
/// little-endian header length, the JSON header (tensor dtype, shape and
/// data offsets, plus string `__metadata__`), then the raw data. The
/// shipped nets are float16 (`rl/half_precision.py`): half the download.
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
      final offsets = (entry['data_offsets'] as List).cast<int>();
      // A copy: the data need not be aligned in [bytes].
      final raw = Uint8List.fromList(
        bytes.sublist(start + offsets[0], start + offsets[1]),
      );
      tensors[key] = switch (entry['dtype']) {
        'F32' => Float64List.fromList(Float32List.view(raw.buffer)),
        'F16' => _fromHalves(Uint16List.view(raw.buffer)),
        final dtype => throw FormatException(
          '$key: $dtype, expected F32 or F16',
        ),
      };
      shapes[key] = (entry['shape'] as List).cast<int>();
    }
    return Safetensors._(tensors, shapes, metadata);
  }

  /// IEEE 754 half-precision [halves] (little-endian, as typed data on
  /// every platform the app runs on) as float64.
  static Float64List _fromHalves(Uint16List halves) {
    final out = Float64List(halves.length);
    for (var i = 0; i < halves.length; i++) {
      final h = halves[i];
      final exponent = (h >> 10) & 0x1f;
      final fraction = h & 0x3ff;
      if (exponent == 0x1f) {
        throw FormatException(
          'non-finite float16 weight (0x${h.toRadixString(16)})',
        );
      }
      // Subnormal (exponent 0): fraction * 2^-24; else (1024 + fraction) *
      // 2^(exponent - 25).
      final magnitude = exponent == 0
          ? fraction * _halfScale[1]
          : (1024 + fraction) * _halfScale[exponent];
      out[i] = (h & 0x8000) == 0 ? magnitude : -magnitude;
    }
    return out;
  }

  /// `_halfScale[e]` = 2^(e - 25): the value of a float16's last fraction
  /// bit at biased exponent e (e = 1 also for the subnormals).
  static final Float64List _halfScale = Float64List.fromList([
    for (var e = 0; e < 32; e++) math.pow(2.0, e - 25).toDouble(),
  ]);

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
