/// Short-lived input. Do not put the draft or its fields in state or effects.
final class Login {
  const Login(this.address, this.username, this.password);
  final String address, username, password;

  @override
  String toString() => 'Login(redacted)';

  ProviderLogin validate() {
    final raw = address.trim();
    if (raw.isEmpty ||
        raw.contains(RegExp(r'[\s\\?#@\x00-\x1f\x7f]')) ||
        raw.startsWith('/') ||
        RegExp(r'%(?![0-9a-fA-F]{2})').hasMatch(raw)) {
      throw SignInFailure.address;
    }
    final explicit = raw.contains('://');
    if (!explicit && RegExp(r'^https?:', caseSensitive: false).hasMatch(raw)) {
      throw SignInFailure.address;
    }
    try {
      final text = explicit ? raw : 'https://$raw';
      final authority = text.split('://')[1].split('/').first;
      final uri = Uri.parse(text);
      if (!{'https', 'http'}.contains(uri.scheme) ||
          authority.endsWith(':') ||
          authority.contains('%') ||
          uri.port <= 0 ||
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
  cancelled,
}

abstract interface class AccountRepository {
  Future<bool> restore();
  Future<void> authenticate(ProviderLogin login, {String? approvedOrigin});
  void cancel();
}
