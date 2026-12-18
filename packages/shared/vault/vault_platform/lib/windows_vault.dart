import 'dart:io';
import 'dart:isolate';

import 'package:vault_core/vault_core.dart';

import 'src/windows_records.dart';
import 'src/windows_storage.dart';

/// Windows only. The host injects this factory at both account boundaries.
CredentialVault createWindowsCredentialVault(VaultAccount account) =>
    WindowsVault(account, _dispatch);

// Capture only this operation, never a session, widget or outstanding Future.
Future<VaultSecret?> _dispatch(WindowsRequest request) => Isolate.run(() {
  if (!Platform.isWindows) throw VaultFailure.inaccessible;
  return request.perform(const CredentialManager());
});
