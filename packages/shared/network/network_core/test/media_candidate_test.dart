import 'package:network_core/network_core.dart';
import 'package:test/test.dart';

void main() {
  test('interactive media can use a public IPv6 literal without a grant', () {
    final source = Uri.parse('http://provider.invalid:8080/video');
    final policy = OriginPolicy(consentedHttp: [source]);
    final media = Uri.parse('http://[2606:4700:4700::1111]:9000/media');
    bool candidate(Uri uri) =>
        policy.isMediaCandidate(source, uri, interactivePlayback: true);
    expect(candidate(media), isFalse);
    expect(candidate(media.replace(scheme: 'https')), isTrue);
    expect(policy.allows(media), isFalse);
    expect(policy.allowsForwarding(source, media), isFalse);
    expect(policy.isMediaCandidate(source, media), isFalse);
    for (final host in [
      '::1',
      'fe80::1',
      '2001:db8::1',
      '::ffff:93.184.216.34',
      'fc00::1',
      '127.1',
      '0177.0.0.1',
      '127.0.0.1',
      '192.168.1.1',
    ]) {
      expect(candidate(media.replace(host: host, scheme: 'https')), isFalse);
    }
  });
}
