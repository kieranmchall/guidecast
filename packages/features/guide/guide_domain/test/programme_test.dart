import 'package:guide_domain/guide_domain.dart';
import 'package:test/test.dart';

void main() {
  test('guide codes are unique and preserve their published meaning', () {
    const codes = {
      GuideFailure.commitFull: 'GD101',
      GuideFailure.commitBusy: 'GD102',
      GuideFailure.read: 'GD103',
      GuideFailure.timeout: 'GD104',
      GuideFailure.denied: 'GD105',
      GuideFailure.invalid: 'GD106',
      GuideFailure.stageFull: 'GD107',
      GuideFailure.stageBusy: 'GD108',
      GuideFailure.stage: 'GD109',
      GuideFailure.commit: 'GD110',
      GuideFailure.unavailable: 'GD111',
      GuideFailure.outage: 'GD112',
      GuideFailure.limited: 'GD113',
      GuideFailure.interrupted: 'GD114',
      GuideFailure.refused: 'GD115',
      GuideFailure.tls: 'GD116',
      GuideFailure.response: 'GD117',
      GuideFailure.download: 'GD118',
      GuideFailure.parsing: 'GD119',
      GuideFailure.timestamp: 'GD120',
      GuideFailure.limit: 'GD121',
      GuideFailure.credentials: 'GD122',
      GuideFailure.cancelled: 'GD123',
      GuideFailure.refresh: 'GD124',
      GuideFailure.readBusy: 'GD125',
      GuideFailure.readInvalid: 'GD126',
      GuideFailure.loginMissing: 'GD127',
      GuideFailure.loginDenied: 'GD128',
      GuideFailure.loginInvalid: 'GD129',
      GuideFailure.loginCleanup: 'GD130',
      GuideFailure.loginUnavailable: 'GD131',
      GuideFailure.storage: 'GD132',
      GuideFailure.stageInvalid: 'GD133',
      GuideFailure.readClosed: 'GD134',
      GuideFailure.stageClosed: 'GD135',
      GuideFailure.commitClosed: 'GD136',
      GuideFailure.serviceClosed: 'GD137',
      GuideFailure.loginClosed: 'GD138',
      GuideFailure.redirectWait: 'GD139',
    };
    expect({
      for (final failure in GuideFailure.values) failure: failure.code,
    }, codes);
    expect(codes.values.toSet(), hasLength(GuideFailure.values.length));
  });

  test(
    'renders local wall time, rejects empty intervals and floating dates',
    () {
      final a = DateTime(2026, 2, 12, 9, 5).toUtc();
      final b = DateTime(2026, 2, 12, 11).toUtc();
      expect(Programme('News', a, b).localTime, '09:05 – 11:00');
      expect(() => Programme('News', a, a), throwsA(GuideFailure.invalid));
      expect(
        () => Programme('News', a.toLocal(), b),
        throwsA(GuideFailure.invalid),
      );
    },
  );
}
