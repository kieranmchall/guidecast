import 'dart:convert';
import 'dart:typed_data';

import 'package:design_system/design_system.dart';
import 'package:flutter_test/flutter_test.dart';

// The tiny static frame occupies one corner of a larger logical screen.
Uint8List _gif(int width, int height) {
  final bytes = base64Decode(
    'R0lGODdhCAAMAIEAANwtHwAAAAAAAAAAACwAAAAACAAMAAAIEgABCBxIsKDBgwgTKlzIsGHBgAA7',
  );
  ByteData.sublistView(bytes)
    ..setUint16(6, width, Endian.little)
    ..setUint16(8, height, Endian.little);
  return bytes;
}

Future<GcPosterFailure?> _inspect(Uint8List bytes) {
  final GcPosterArtwork artwork = (
    bytes: bytes,
    explainFailure: null,
    localAddress: null,
  );
  return artwork.inspectSize();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'poster descriptor checks each source bound before requesting a frame',
    () async {
      for (final (width, height, expected) in [
        (4096, 12, null),
        (4097, 12, GcPosterFailure.dimensionLimit),
        (8, 4097, GcPosterFailure.dimensionLimit),
        (4000, 2000, null),
        (4000, 2001, GcPosterFailure.pixelLimit),
        (4097, 2001, GcPosterFailure.dimensionLimit),
      ]) {
        expect(await _inspect(_gif(width, height)), expected);
      }
      expect(await _inspect(Uint8List(1)), GcPosterFailure.malformed);
    },
  );
}
