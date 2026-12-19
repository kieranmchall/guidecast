part of 'engine.dart';

@Native<Int Function(Pointer<Void>, Pointer<Uint8>, Int)>(symbol: 'gc_attach')
external int _attach(Pointer<Void> handle, Pointer<Uint8> bytes, int size);

@Native<Int Function(Pointer<Void>, Int)>(symbol: 'gc_external')
external int _external(Pointer<Void> handle, int index);

@Native<Pointer<Void> Function(Int, Int64, Int, Int, Pointer<Int>)>(
  symbol: 'gc_create',
)
external Pointer<Void> _create(
  int format,
  int length,
  int silent,
  int priorFailure,
  Pointer<Int> failure,
);
@Native<Void Function(Pointer<Void>)>(symbol: 'gc_destroy')
external void _destroy(Pointer<Void> handle);
@Native<Int64 Function(Pointer<Void>)>(symbol: 'gc_want')
external int _want(Pointer<Void> handle);
@Native<Int Function(Pointer<Void>, Int64, Pointer<Uint8>, Int)>(
  symbol: 'gc_feed',
)
external int _feed(
  Pointer<Void> handle,
  int offset,
  Pointer<Uint8> bytes,
  int length,
);
@Native<Int Function(Pointer<Void>)>(symbol: 'gc_event')
external int _event(Pointer<Void> handle);
@Native<Int64 Function(Pointer<Void>, Int)>(symbol: 'gc_status')
external int _status(Pointer<Void> handle, int key);
@Native<Int Function(Pointer<Void>, Int)>(symbol: 'gc_track')
external int _track(Pointer<Void> handle, int index);
@Native<Int Function(Pointer<Void>, Int)>(symbol: 'gc_language')
external int _language(Pointer<Void> handle, int index);
@Native<Int64 Function(Pointer<Void>, Int)>(symbol: 'gc_track_identity')
external int _trackIdentity(Pointer<Void> handle, int index);
@Native<Int Function(Pointer<Void>, Int, Int64)>(symbol: 'gc_command')
external int _command(Pointer<Void> handle, int op, int value);
@Native<Int Function(Pointer<Void>, Int, Int, Pointer<Uint8>, Int)>(
  symbol: 'gc_draw',
)
external int _draw(
  Pointer<Void> handle,
  int w,
  int h,
  Pointer<Uint8> pixels,
  int resized,
);
@Native<Double Function(Pointer<Void>)>(symbol: 'gc_frame_rate')
external double _frameRate(Pointer<Void> handle);
