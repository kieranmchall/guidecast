@DefaultAsset('package:player_mpv/src/engine.dart')
library;

import 'dart:ffi';
import 'dart:io';

enum IdleActivityStage { link, acquire, release }

/// Only fixed diagnostics for the private idle-sleep operation. A platform
/// without a binding has no idle request and no failure to report.
enum IdleActivityFailure implements Exception {
  linkage(IdleActivityStage.link, 'AW101'),
  refused(IdleActivityStage.acquire, 'AW102'),
  acquisition(IdleActivityStage.acquire, 'AW100'),
  release(IdleActivityStage.release, 'AW103');

  const IdleActivityFailure(this.stage, this.code);
  final IdleActivityStage stage;
  final String code;
}

@Native<Pointer<Void> Function(Bool)>(symbol: 'gc_activity_begin')
external Pointer<Void> _begin(bool acquire);

@Native<Void Function(Pointer<Void>)>(symbol: 'gc_activity_end')
external void _end(Pointer<Void> token);

/// Resolve both symbols before acquiring a token. The probes request no
/// system activity and are safe to run without an application window.
void checkActivityLinkage() {
  try {
    _end(nullptr);
    if (_begin(false) != nullptr) throw IdleActivityFailure.linkage;
  } catch (_) {
    throw IdleActivityFailure.linkage;
  }
}

/// The returned release owns only this activity. An unavailable platform
/// or binding must not interrupt playback or expose native diagnostics.
void Function()? preventIdleSleep() {
  if (!Platform.isMacOS) return null;
  checkActivityLinkage();
  final Pointer<Void> token;
  try {
    token = _begin(true);
  } catch (_) {
    throw IdleActivityFailure.acquisition;
  }
  if (token == nullptr) throw IdleActivityFailure.refused;
  var active = true;
  return () {
    if (!active) return;
    active = false;
    try {
      _end(token);
    } catch (_) {
      throw IdleActivityFailure.release;
    }
  };
}
