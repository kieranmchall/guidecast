import 'dart:io';

import 'package:account_application/account_application.dart';
import 'package:account_data/account_data.dart';
import 'package:account_domain/account_domain.dart';
import 'package:account_domain/subtitles.dart';
import 'package:network_core/network_core.dart';
import 'package:network_dio/network_dio.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_platform/vault_platform.dart';

// Even with followLinks disabled, listSync resolves the directory itself.
// A trailing separator can make lstat follow the final link on Unix.
FileSystemEntityType _rootType(Directory home) {
  final trailing = RegExp(Platform.isWindows ? r'[/\\]+$' : r'/+$');
  final path = home.path.replaceFirst(trailing, '');
  if (path.isEmpty) throw VaultFailure.invalid;
  return FileSystemEntity.typeSync(path, followLinks: false);
}

void _requireHome(Directory home) {
  if (_rootType(home) != FileSystemEntityType.directory) {
    throw VaultFailure.invalid;
  }
}

/// Open once at startup. The account file holds only a random vault handle.
/// A corrupt handle is a recovery case, never a reason to create a new one.
VaultAccount _openHandle(Directory home) {
  if (_rootType(home) == FileSystemEntityType.notFound) {
    home.createSync(recursive: true);
  }
  _requireHome(home);
  final file = File('${home.path}/account.id');
  if (FileSystemEntity.isLinkSync(file.path)) throw VaultFailure.invalid;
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
    return AccountHost._(home, account, vault, connect, now);
  }
  AccountHost._(
    this._home,
    this.account,
    this._vault,
    NetworkClient Function(OriginPolicy) connect,
    DateTime Function() now,
  ) {
    _accounts = XtreamAccounts(
      _vault,
      connect,
      now: now,
      detailedStorageErrors: true,
      commitAccount: _reset.commit,
    );
  }
  final Directory _home;
  final VaultAccount account;
  final CredentialVault _vault;
  late final XtreamAccounts _accounts;
  late final _reset = _StartupReset(this);
  late final signIn = SignIn(_accounts, reset: _reset);
  late final editor = EditAccount(
    _accounts,
    bindSubtitleChanges: _bindSubtitleChanges,
  );
  bool _closed = false;

  SubtitleCommit _bindSubtitleChanges() {
    final library = libraryId;
    return (write) async {
      if (_closed || !_accounts.signedIn || library != libraryId) {
        throw EditIssue.changed;
      }
      await _reset.commitSubtitle(write);
    };
  }

  /// Available only after authentication or offline restoration.
  String get libraryId => (_accounts.library ?? account).id;
  OriginPolicy get activePolicy => _accounts.activePolicy;

  void close() {
    _closed = true;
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

  // A reset preserves the installation's vault handle. A separate, opaque
  // generation invalidates confirmations from an older host even after
  // the replacement account has signed in.
  File get _completed =>
      File('${host._home.path}/${host.account.id}.signout.completed');
  String? _observed;

  void _checkGeneration() {
    _requireHome(host._home);
    final file = _completed;
    final type = FileSystemEntity.typeSync(file.path, followLinks: false);
    final String current;
    if (type == FileSystemEntityType.notFound) {
      current = '';
    } else if (type == FileSystemEntityType.file &&
        file.lengthSync() == host.account.id.length) {
      current = VaultAccount.restore(file.readAsStringSync()).id;
    } else {
      throw VaultFailure.invalid;
    }
    _observed ??= current;
    if (_observed != current) {
      throw const ResetBlocked(ResetStage.inspect, ResetCause.changed);
    }
  }

  String _name(FileSystemEntity entry) =>
      entry.uri.pathSegments.lastWhere((part) => part.isNotEmpty);

  List<FileSystemEntity> _entries() {
    _checkGeneration();
    return host._home.listSync(followLinks: false);
  }

  void _requireOwner({File? marker}) {
    _checkGeneration();
    final handle = File('${host._home.path}/account.id');
    if (FileSystemEntity.typeSync(handle.path, followLinks: false) !=
            FileSystemEntityType.file ||
        handle.lengthSync() != host.account.id.length ||
        handle.readAsStringSync() != host.account.id ||
        (marker != null &&
            FileSystemEntity.typeSync(marker.path, followLinks: false) !=
                FileSystemEntityType.file)) {
      throw VaultFailure.invalid;
    }
  }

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

  File get _lock => File('${host._home.path}/${host.account.id}.signout.lock');

  @override
  bool get pending {
    if (_mutating.contains(host.account.id)) throw _busy;
    final found = _pending();
    // A different process may have published the next generation while
    // its vault write is still pending. Do not start a session in between.
    try {
      final lock = _lock;
      _requireHome(host._home);
      final type = FileSystemEntity.typeSync(lock.path, followLinks: false);
      if (type == FileSystemEntityType.notFound) return found;
      if (type != FileSystemEntityType.file) throw VaultFailure.invalid;
      final stream = lock.openSync();
      try {
        try {
          stream.lockSync(FileLock.shared);
        } on FileSystemException {
          throw _busy;
        }
        _checkGeneration();
        return found;
      } finally {
        stream.closeSync();
      }
    } on ResetBlocked {
      rethrow;
    } catch (error) {
      throw _failure(ResetStage.inspect, error);
    }
  }

  bool _pending() {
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

  // POSIX file locks are process-scoped. Also exclude a second host in
  // the running app until the first vault operation has actually finished.
  static final _mutating = <String>{};
  static const _busy = ResetBlocked(ResetStage.inspect, ResetCause.busy);

  @override
  Future<void> erase() async {
    if (_mutating.contains(host.account.id)) throw _busy;
    await host._accounts.resetRecovery(
      () => _exclusive(_clear),
      resuming: pending,
    );
  }

  // Advance the generation before touching the vault. A failed write may
  // require another attempt but must never revive an earlier confirmation.
  Future<void> _commit(Future<void> Function() write) => _exclusive(() async {
    _requireOwner();
    if (_pending()) {
      throw const ResetBlocked(ResetStage.interrupted, ResetCause.pending);
    }
    final next = VaultAccount.generate().id;
    final staging = File('${host._home.path}/$next.generation');
    staging.createSync(exclusive: true);
    staging.writeAsStringSync(next, flush: true);
    _requireOwner();
    staging.renameSync(_completed.path);
    _observed = next;
    await write();
  });

  Future<void> commitSubtitle(Future<void> Function() write) async {
    try {
      await _commit(write);
    } on ResetBlocked catch (failure) {
      throw switch (failure.cause) {
        ResetCause.changed => EditIssue.changed,
        ResetCause.busy => SubtitleCause.busy,
        ResetCause.pending || ResetCause.incomplete => SubtitleCause.cleanup,
        ResetCause.invalid => SubtitleCause.invalid,
        ResetCause.denied => SubtitleCause.denied,
        ResetCause.files || ResetCause.failed => SubtitleCause.storage,
        _ => SubtitleCause.unknown,
      };
    } on PathAccessException {
      throw SubtitleCause.denied;
    } on FileSystemException {
      throw SubtitleCause.storage;
    } on VaultFailure {
      throw SubtitleCause.invalid;
    }
  }

  Future<void> commit(Future<void> Function() write) async {
    try {
      await _commit(write);
    } on ResetBlocked catch (failure) {
      throw switch (failure.cause) {
        ResetCause.changed ||
        ResetCause.busy ||
        ResetCause.pending => EditIssue.changed,
        ResetCause.invalid => EditIssue.writeInvalid,
        ResetCause.denied => EditIssue.writeDenied,
        _ => EditIssue.writeFailed,
      };
    } on PathAccessException {
      throw EditIssue.writeDenied;
    } on FileSystemException {
      throw EditIssue.writeFailed;
    }
  }

  Future<void> _exclusive(Future<void> Function() operation) async {
    final id = host.account.id;
    if (!_mutating.add(id)) throw _busy;
    var entered = false;
    try {
      _requireOwner();
      final lock = _lock;
      if (!lock.existsSync()) lock.createSync(exclusive: true);
      if (FileSystemEntity.typeSync(lock.path, followLinks: false) !=
          FileSystemEntityType.file) {
        throw VaultFailure.invalid;
      }
      // Keep a stable lock file across marker renames and process restarts.
      final stream = lock.openSync(mode: FileMode.append);
      try {
        try {
          stream.lockSync(FileLock.exclusive);
        } on FileSystemException {
          throw _busy;
        }
        entered = true;
        await operation();
      } finally {
        stream.closeSync();
      }
    } on ResetBlocked {
      rethrow;
    } catch (error) {
      if (entered) rethrow;
      throw _failure(ResetStage.mark, error);
    } finally {
      _mutating.remove(id);
    }
  }

  Future<void> _clear() async {
    var step = ResetStage.mark;
    try {
      _requireOwner();
      final marker = File('${host._home.path}/$_marker');
      if (!_pending()) marker.createSync(exclusive: true);
      _requireOwner(marker: marker);
      final next = VaultAccount.generate().id;
      marker.writeAsStringSync(next, flush: true);
      step = ResetStage.library;
      final files = _entries()
          .where((file) => _library.hasMatch(_name(file)))
          .toList();
      if (files.any((file) => file is! File)) throw VaultFailure.invalid;
      for (final file in files) {
        _requireOwner(marker: marker);
        file.deleteSync();
      }
      step = ResetStage.vault;
      _requireOwner(marker: marker);
      await host._vault.clear();
      step = ResetStage.verify;
      _requireOwner(marker: marker);
      for (final key in [
        VaultKey.login,
        VaultKey.guide,
        VaultKey.verifier,
        VaultKey.openSubtitles,
      ]) {
        try {
          await host._vault.read(key);
        } on VaultFailure catch (failure) {
          if (failure == VaultFailure.missing) {
            _requireOwner(marker: marker);
            continue;
          }
          rethrow;
        }
        throw VaultFailure.cleanupRequired;
      }
      if (_entries().any((file) => _library.hasMatch(_name(file)))) {
        throw VaultFailure.cleanupRequired;
      }
      step = ResetStage.finish;
      _requireOwner(marker: marker);
      if (marker.lengthSync() != next.length ||
          marker.readAsStringSync() != next) {
        throw const ResetBlocked(ResetStage.inspect, ResetCause.changed);
      }
      // Publish the generation and retire the pending flag in one rename.
      marker.renameSync(_completed.path);
      _observed = next;
    } on ResetBlocked {
      rethrow;
    } catch (error) {
      throw _failure(step, error);
    }
  }
}
