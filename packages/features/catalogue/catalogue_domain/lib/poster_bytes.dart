part of 'catalogue_domain.dart';

// Some native decoders recover truncated files or display frame zero of
// unsupported animations. Reject incomplete envelopes before invoking them.
PosterCause? _inspectPoster(Uint8List bytes) {
  final n = bytes.length;
  final data = ByteData.sublistView(bytes);
  bool tag(int at, String value) =>
      at >= 0 &&
      at + value.length <= n &&
      String.fromCharCodes(bytes, at, at + value.length) == value;
  const bad = PosterCause.corrupt;
  if (tag(0, '\xff\xd8\xff')) {
    return _jpegEnvelope(bytes, data);
  }
  if (tag(0, '\x89PNG\r\n\x1a\n')) {
    var i = 8;
    while (i + 12 <= n) {
      final size = data.getUint32(i);
      if (tag(i + 4, 'acTL')) return PosterCause.animatedImage;
      if (tag(i + 4, 'IEND')) return size == 0 && i + 12 == n ? null : bad;
      i += 12 + size;
    }
    return bad;
  }
  if (tag(0, 'GIF87a') || tag(0, 'GIF89a')) {
    return n >= 14 && bytes.last == 59 ? null : bad;
  }
  if (tag(0, 'RIFF') && tag(8, 'WEBP')) {
    if (data.getUint32(4, Endian.little) + 8 != n) return bad;
    if (tag(12, 'VP8X') && n > 20 && bytes[20] & 2 != 0) {
      return PosterCause.animatedImage;
    }
    return null;
  }
  if (tag(4, 'ftypavif')) {
    final length = data.getUint32(0);
    return length >= 16 && length < n ? null : bad;
  }
  if (tag(0, 'BM')) {
    // Only uncompressed Windows RGB with a BITMAPINFOHEADER.
    if (n < 54 ||
        data.getUint32(2, Endian.little) != n ||
        data.getUint32(10, Endian.little) != 54 ||
        data.getUint32(14, Endian.little) != 40 ||
        data.getUint16(26, Endian.little) != 1 ||
        data.getUint16(28, Endian.little) != 24 ||
        data.getUint32(30, Endian.little) != 0)
      return bad;
    const columnsAt = 18, rowsAt = 22;
    final width = data.getInt32(columnsAt, Endian.little);
    final height = data.getInt32(rowsAt, Endian.little).abs();
    if (width <= 0 || height == 0 || width > n || height > n) return bad;
    return 54 + ((width * 3 + 3) & ~3) * height == n ? null : bad;
  }
  // Preserve the generic decode failure for unrecognisable or partial data.
  if (tag(0, 'MZ') || tag(0, '\x7fELF') || tag(4, 'ftyp') || tag(0, 'RIFF')) {
    return PosterCause.unsupportedImage;
  }
  return bad;
}

// Walk top-level JPEG markers. Segment lengths skip embedded thumbnails.
// Within a compressed scan a stuffed FF byte or restart is not a new segment.
// A progressive frame may have many scans but only one terminal EOI.
PosterCause? _jpegEnvelope(Uint8List bytes, ByteData data) {
  const bad = PosterCause.corrupt;
  const prefix = 255, start = 216, end = 217, scan = 218;
  const restartFirst = 208, restartLast = 215;
  var at = 2; // SOI already checked.
  var scanning = false;
  var sawScan = false;
  while (at < bytes.length) {
    if (bytes[at++] != prefix) {
      if (!scanning) return bad;
      continue;
    }
    while (at < bytes.length && bytes[at] == prefix) {
      at++;
    }
    if (at == bytes.length) return bad;
    final marker = bytes[at++];
    if (marker == 0 || marker >= restartFirst && marker <= restartLast) {
      if (!scanning) return bad;
      continue;
    }
    if (marker == end) {
      if (!sawScan) return bad;
      if (at == bytes.length) return null;
      if (at + 1 < bytes.length &&
          bytes[at] == prefix &&
          bytes[at + 1] == start) {
        return PosterCause.animatedImage;
      }
      return bad;
    }
    if (marker == start || marker < 192 || at + 2 > bytes.length) return bad;
    final length = data.getUint16(at);
    if (length < 2 || at + length > bytes.length) return bad;
    at += length;
    scanning = marker == scan;
    if (scanning) sawScan = true;
  }
  return bad;
}
