import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:vault_core/vault_core.dart';

// Leave room for current-user DPAPI within WinCred's 2560-byte limit.
const windowsRecordLimit = 2048;

abstract interface class WindowsRecords {
  Uint8List? read(String target);
  void write(String target, Uint8List data);
  void remove(String target);
}

@Native<
  Uint32 Function(Pointer<Utf16>, Uint32, Pointer<Uint8>, Pointer<Uint32>)
>(symbol: 'gc_windows_credential')
external int _credential(
  Pointer<Utf16> target,
  int action,
  Pointer<Uint8> data,
  Pointer<Uint32> length,
);

enum _Operation { read, write, remove }

VaultFailure windowsFailure(int status) => switch (status) {
  // ERROR_INVALID_DATA or NTE_BAD_DATA during DPAPI decoding.
  13 || 2148073477 => VaultFailure.invalid,
  // Access denied, cancellation, missing privilege, NTE_PERM.
  5 || 1223 || 1314 || 2148073488 => VaultFailure.denied,
  // Unsupported, disabled/stopped service, not logged in, no such session.
  50 || 1058 || 1062 || 1245 || 1312 => VaultFailure.inaccessible,
  // DPAPI key unavailable (NTE_BAD_KEY_STATE, NTE_BAD_KEYSET).
  2148073483 || 2148073494 => VaultFailure.inaccessible,
  _ => VaultFailure.failed,
};

final class CredentialManager implements WindowsRecords {
  const CredentialManager();

  @override
  Uint8List? read(String target) => _call(target, _Operation.read);
  @override
  void write(String target, Uint8List data) =>
      _call(target, _Operation.write, data);
  @override
  void remove(String target) => _call(target, _Operation.remove);

  Uint8List? _call(String target, _Operation operation, [Uint8List? value]) =>
      using((arena) {
        final buffer = arena<Uint8>(windowsRecordLimit);
        final bytes = buffer.asTypedList(windowsRecordLimit);
        final length = arena<Uint32>()
          ..value = value?.length ?? windowsRecordLimit;
        try {
          if (value != null) bytes.setAll(0, value);
          final status = _credential(
            target.toNativeUtf16(allocator: arena),
            operation.index,
            buffer,
            length,
          );
          // Only the wrapper's absent-target sentinel permits setup.
          if (status == 4294967295 && operation != _Operation.write)
            return null;
          if (status != 0) throw windowsFailure(status);
          return operation == _Operation.read
              ? bytes.sublist(0, length.value)
              : null;
        } finally {
          bytes.fillRange(0, bytes.length, 0);
        }
      });
}
