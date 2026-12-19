import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show MethodChannel, PlatformException;
import 'package:flutter/widgets.dart' show WidgetsFlutterBinding;
import 'package:vault_core/vault_core.dart';
import 'package:vault_platform/vault_platform.dart';

const _storage = MethodChannel('guidecast.android/storage');

Future<T> _invoke<T extends Object>(
  String action, [
  Map<String, Object?>? request,
]) async {
  try {
    final response = await _storage.invokeMethod<T>(action, request);
    if (response != null) return response;
  } on PlatformException catch (error) {
    throw switch (error.code) {
      'missing' when action == 'read' => VaultFailure.missing,
      'denied' => VaultFailure.denied,
      'inaccessible' => VaultFailure.inaccessible,
      'invalid' => VaultFailure.invalid,
      'cleanupRequired' => VaultFailure.cleanupRequired,
      _ => VaultFailure.failed,
    };
  } catch (_) {
    throw VaultFailure.inaccessible;
  }
  throw VaultFailure.failed;
}

/// Resolve the private, backup-excluded root before opening any account files.
Future<Directory> androidApplicationDirectory() async {
  WidgetsFlutterBinding.ensureInitialized();
  final path = await _invoke<String>('directory');
  final home = Directory(path);
  if (!home.isAbsolute || !path.endsWith('/no_backup/guidecast')) {
    throw VaultFailure.inaccessible;
  }
  return home;
}

CredentialVault openAndroidVault(VaultAccount account) => createAndroidVault(
  account,
  (action, id, slot, record) => _invoke<Uint8List>(action, {
    'account': id,
    'slot': slot,
    if (record != null) 'record': record,
  }),
);
