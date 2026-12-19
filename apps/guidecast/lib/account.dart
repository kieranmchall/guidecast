import 'dart:io';

import 'package:account_application/account_application.dart';
import 'package:account_data/account_data.dart';
import 'package:network_core/network_core.dart';
import 'package:network_dio/network_dio.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_platform/vault_platform.dart';

/// Open once at startup. The only ordinary file is a random vault handle.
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
      account,
      vault,
      XtreamAccounts(vault, connect, now: now, detailedStorageErrors: true),
    );
  }
  AccountHost._(this.account, this._vault, this._accounts);
  final VaultAccount account;
  final CredentialVault _vault;
  final XtreamAccounts _accounts;
  late final signIn = SignIn(_accounts);
  late final editor = EditAccount(_accounts);

  /// Available only after authentication or offline restoration.
  String get libraryId => (_accounts.library ?? account).id;
  OriginPolicy get activePolicy => _accounts.activePolicy;

  void close() {
    _accounts.cancel();
    _vault.close();
  }
}
