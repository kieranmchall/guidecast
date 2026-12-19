@DefaultAsset('package:player_mpv/src/engine.dart')
library;

import 'dart:ffi';
import 'dart:io';

typedef _RemoteEvent = Void Function(Int);

@Native<Pointer<Void> Function(Pointer<NativeFunction<_RemoteEvent>>)>(
  symbol: 'gc_media_open',
)
external Pointer<Void> _open(Pointer<NativeFunction<_RemoteEvent>> send);

@Native<Void Function(Pointer<Void>, Bool, Bool)>(symbol: 'gc_media_update')
external void _update(Pointer<Void> owner, bool paused, bool seekable);

@Native<Void Function(Pointer<Void>)>(symbol: 'gc_media_close')
external void _close(Pointer<Void> owner);

/// The operation is registration with the Mac remote command center.
/// Never expose an FFI exception or native system message to the host.
enum MediaRegistrationStage { link, register }

enum MediaRegistrationFailure implements Exception {
  linkage(MediaRegistrationStage.link),
  unavailable(MediaRegistrationStage.register),
  unknown(MediaRegistrationStage.register);

  const MediaRegistrationFailure(this.stage);
  final MediaRegistrationStage stage;
}

/// Resolve every symbol before lending a callback to the native side.
/// The native null probes cannot change the active session or system state.
void checkMediaControlLinkage() {
  try {
    if (_open(nullptr) != nullptr) throw MediaRegistrationFailure.linkage;
    _update(nullptr, false, false);
    _close(nullptr);
  } catch (_) {
    throw MediaRegistrationFailure.linkage;
  }
}

/// A disposable command registration for one on-demand session. Bindings
/// are structural so the adapter need not know the playback feature.
({void Function(bool paused, bool seekable) update, void Function() close})?
connectMediaControls(
  ({
    void Function(bool? paused) playback,
    void Function(bool forward) skip,
    void Function(bool forward, bool pressed) seek,
  })
  commands,
) {
  if (!Platform.isMacOS) return null;
  checkMediaControlLinkage();
  var active = true;
  final listener = NativeCallable<_RemoteEvent>.listener((int command) {
    if (!active) return;
    switch (command) {
      case 1:
        commands.playback(false);
      case 2:
        commands.playback(true);
      case 3:
        commands.playback(null);
      case 4:
      case 5:
        commands.skip(command == 5);
      case 6:
      case 7:
      case 8:
      case 9:
        commands.seek(command >= 8, command.isEven);
    }
  });
  final Pointer<Void> owner;
  try {
    owner = _open(listener.nativeFunction);
  } catch (_) {
    listener.close();
    throw MediaRegistrationFailure.unknown;
  }
  if (owner == nullptr) {
    listener.close();
    throw MediaRegistrationFailure.unavailable;
  }
  ({bool paused, bool seekable})? last;
  return (
    update: (paused, seekable) {
      final state = (paused: paused, seekable: seekable);
      if (!active || state == last) return;
      _update(owner, paused, seekable);
      last = state;
    },
    close: () {
      if (!active) return;
      active = false;
      _close(owner);
      listener.close();
    },
  );
}
