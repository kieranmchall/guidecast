import 'dart:io';

import 'package:account_application/account_application.dart';
import 'package:account_data/account_data.dart';
import 'package:network_core/network_core.dart';
import 'package:network_dio/network_dio.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_platform/vault_platform.dart';

/// Open once at startup. The account file holds only a random vault handle.
/// A corrupt handle is a recovery case, never a reason to create a new one.
VaultAccount _openHandle(Directory home) {
  home.createSync(recursive: true);
  final file = File('${home.path}/account.id');
  if (!file.existsSync()) {
    final account = VaultAccount.generate();
    file.createSync(exclusive: true);
    file.writeAsStringSync(account.id, flush: true);
    return account;
  }
  return VaultAccount.restore(file.readAsStringSync());
}

final class AccountHost {
  factory AccountHost(
    Directory home, {
    CredentialVault Function(VaultAccount) openVault = createCredentialVault,
    NetworkClient Function(OriginPolicy) connect = createNetworkClient,
    DateTime Function() now = DateTime.now,
  }) {
    final account = _openHandle(home);
    final vault = openVault(account);
    return AccountHost._(
      home,
      account,
      vault,
      XtreamAccounts(vault, connect, now: now, detailedStorageErrors: true),
    );
  }
  AccountHost._(this._home, this.account, this._vault, this._accounts);
  final Directory _home;
  final VaultAccount account;
  final CredentialVault _vault;
  final XtreamAccounts _accounts;
  late final signIn = SignIn(_accounts, reset: _StartupReset(this));
  late final editor = EditAccount(_accounts);

  /// Available only after authentication or offline restoration.
  String get libraryId => (_accounts.library ?? account).id;
  OriginPolicy get activePolicy => _accounts.activePolicy;

  void close() {
    _accounts.cancel();
    _vault.close();
  }
}

/// A failed login read also hides the random library ID. This application
/// directory holds one installation. Match only its generated SQLite names
/// and sidecars, never recurse and never follow links.
final class _StartupReset implements StartupReset {
  _StartupReset(this.host);
  final AccountHost host;
  static final _library = RegExp(
    r'^[a-f0-9]{32}\.sqlite(?:-wal|-shm|-journal)?$',
  );
  static const _suffix = '.signout.pending';
  String get _marker => '${host.account.id}$_suffix';

  String _name(FileSystemEntity entry) =>
      entry.uri.pathSegments.lastWhere((part) => part.isNotEmpty);

  List<FileSystemEntity> _entries() => host._home.listSync(followLinks: false);

  ResetBlocked _failure(ResetStage stage, Object failure) =>
      ResetBlocked(stage, switch (failure) {
        PathAccessException() || VaultFailure.denied => ResetCause.denied,
        FileSystemException() => ResetCause.files,
        VaultFailure.inaccessible => ResetCause.unavailable,
        VaultFailure.invalid => ResetCause.invalid,
        VaultFailure.missing => ResetCause.missing,
        VaultFailure.failed => ResetCause.failed,
        VaultFailure.closed => ResetCause.closed,
        VaultFailure.cleanupRequired => ResetCause.incomplete,
        _ => ResetCause.unknown,
      });

  @override
  bool get pending {
    try {
      var found = false;
      for (final entry in _entries()) {
        final name = _name(entry);
        if (!name.endsWith(_suffix)) continue;
        // Never finish a prior installation's wipe against a new vault.
        if (name != _marker || entry is! File) {
          throw const ResetBlocked(ResetStage.inspect, ResetCause.invalid);
        }
        found = true;
      }
      return found;
    } on ResetBlocked {
      rethrow;
    } catch (error) {
      throw _failure(ResetStage.inspect, error);
    }
  }

  @override
  Future<void> erase() =>
      host._accounts.resetRecovery(_clear, resuming: pending);

  Future<void> _clear() async {
    var step = ResetStage.mark;
    try {
      final handle = File('${host._home.path}/account.id');
      if (FileSystemEntity.typeSync(handle.path, followLinks: false) !=
              FileSystemEntityType.file ||
          handle.lengthSync() != host.account.id.length ||
          handle.readAsStringSync() != host.account.id) {
        throw VaultFailure.invalid;
      }
      final marker = File('${host._home.path}/$_marker');
      if (!pending) {
        marker.createSync(exclusive: true);
        marker.writeAsStringSync('1', flush: true);
      }
      if (FileSystemEntity.typeSync(marker.path, followLinks: false) !=
          FileSystemEntityType.file) {
        throw VaultFailure.invalid;
      }
      step = ResetStage.library;
      final files = _entries()
          .where((file) => _library.hasMatch(_name(file)))
          .toList();
      if (files.any((file) => file is! File)) throw VaultFailure.invalid;
      for (final file in files) {
        file.deleteSync();
      }
      step = ResetStage.vault;
      await host._vault.clear();
      step = ResetStage.verify;
      for (final key in [VaultKey.login, VaultKey.guide, VaultKey.verifier]) {
        try {
          await host._vault.read(key);
        } on VaultFailure catch (failure) {
          if (failure == VaultFailure.missing) continue;
          rethrow;
        }
        throw VaultFailure.cleanupRequired;
      }
      if (_entries().any((file) => _library.hasMatch(_name(file)))) {
        throw VaultFailure.cleanupRequired;
      }
      step = ResetStage.finish;
      marker.deleteSync();
    } on ResetBlocked {
      rethrow;
    } catch (error) {
      throw _failure(step, error);
    }
  }
}
