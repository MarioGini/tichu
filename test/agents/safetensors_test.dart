import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/nn/safetensors.dart';

/// A safetensors file with one tensor `t` of [dtype] holding [data].
Uint8List _file(String dtype, Uint8List data) {
  final header = utf8.encode(
    jsonEncode({
      '__metadata__': {'kind': 'test'},
      't': {
        'dtype': dtype,
        'shape': [data.length ~/ (dtype == 'F16' ? 2 : 4)],
        'data_offsets': [0, data.length],
      },
    }),
  );
  final length = ByteData(8)..setUint32(0, header.length, Endian.little);
  return Uint8List.fromList([
    ...length.buffer.asUint8List(),
    ...header,
    ...data,
  ]);
}

void main() {
  test('reads float16 tensors', () {
    // Bit patterns and their values: normal, negative, fraction bits,
    // smallest subnormal, largest subnormal, largest finite, zeros.
    const halves = {
      0x3c00: 1.0,
      0xc000: -2.0,
      0x3555: 0.333251953125,
      0x0001: 5.960464477539063e-8,
      0x03ff: 6.097555160522461e-5,
      0x7bff: 65504.0,
      0x0000: 0.0,
      0x8000: -0.0,
    };
    final data = Uint16List.fromList(halves.keys.toList());
    final file = Safetensors.parse(_file('F16', data.buffer.asUint8List()));
    expect(file.tensor('t', [halves.length]), halves.values.toList());
    expect(file.metadata, {'kind': 'test'});
  });

  test('reads float32 tensors as before', () {
    final data = Float32List.fromList([1.5, -0.25, 3e-7]);
    final file = Safetensors.parse(_file('F32', data.buffer.asUint8List()));
    expect(file.tensor('t', [3]), data.toList());
  });

  test('rejects a non-finite float16 weight', () {
    final data = Uint16List.fromList([0x3c00, 0x7c00]); // 1.0, +inf
    expect(
      () => Safetensors.parse(_file('F16', data.buffer.asUint8List())),
      throwsFormatException,
    );
  });
}
