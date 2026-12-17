/// Short-lived input. Do not put the draft or its fields in state or effects.
final class Login {
  const Login(this.address, this.username, this.password);
  final String address, username, password;

  @override
  String toString() => 'Login(redacted)';

  ProviderLogin validate() {
    final raw = address.trim();
    if (raw.isEmpty ||
        raw.contains(RegExp(r'[\s\\?#\x00-\x1f\x7f]')) ||
        raw.startsWith('/') ||
        RegExp(r'%(?![0-9a-fA-F]{2})').hasMatch(raw)) {
      throw SignInFailure.address;
    }
    // Uri.parse normalises signed and hexadecimal ports. Verify the literal
    // destination first so a typo cannot route a password to another port.
    final scheme = RegExp(r'^https?://', caseSensitive: false).firstMatch(raw);
    if (scheme == null &&
        RegExp(r'^https?[:/]', caseSensitive: false).hasMatch(raw)) {
      throw SignInFailure.address;
    }
    final authority = raw.substring(scheme?.end ?? 0).split('/').first;
    if (!RegExp(r'^(?:\[[0-9a-fA-F:.]+\]|[a-zA-Z0-9.-]+)(?::[0-9]+)?$')
        .hasMatch(authority)) {
      throw SignInFailure.address;
    }
    try {
      final uri = Uri.parse(scheme == null ? 'https://$raw' : raw);
      if (uri.port <= 0 ||
          uri.port > 65535 ||
          uri.host.isEmpty ||
          (!uri.host.contains(':') &&
              uri.host
                  .split('.')
                  .any(
                    (part) =>
                        !RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$')
                            .hasMatch(part),
                  ))) {
        throw SignInFailure.address;
      }
      if (username.trim().isEmpty || password.isEmpty)
        throw SignInFailure.fields;
      return ProviderLogin._(
        uri.replace(path: uri.path.replaceFirst(RegExp(r'/+$'), '')),
        username,
        password,
      );
    } on SignInFailure {
      rethrow;
    } catch (_) {
      throw SignInFailure.address;
    }
  }
}

final class ProviderLogin {
  const ProviderLogin._(this.server, this.username, this.password);
  final Uri server;
  final String username, password;
  String? get insecureOrigin => server.scheme == 'http' ? server.origin : null;
  @override
  String toString() => 'ProviderLogin(redacted)';
}

enum SignInFailure implements Exception {
  address,
  fields,
  rejected,
  expired,
  unreachable,
  certificate,
  redirect,
  malformed,
  storage,
  accessDenied,
  differentAccount,
  cancelled,
}

abstract interface class AccountRepository {
  Future<bool> restore();
  Future<void> authenticate(ProviderLogin login, {String? approvedOrigin});
  void cancel();
}
