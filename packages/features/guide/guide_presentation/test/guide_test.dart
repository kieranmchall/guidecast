import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:guide_application/guide_application.dart';
import 'package:guide_domain/guide_domain.dart';
import 'package:guide_presentation/guide_presentation.dart';

class _Saved implements GuideRepository {
  @override
  final lastSuccess = DateTime.utc(2026);
  final writing = Completer<void>();
  @override
  Future<void> refresh() => writing.future;
  @override
  void cancel() {}
  @override
  List<Programme> read(String channel, DateTime from, DateTime until) =>
      channel == 'known'
      ? [Programme('News', from, from.add(const Duration(hours: 1)))]
      : [];
}

void main() {
  test('visible stations retain their current show while refresh is in flight and after failure', () async {
    final store = _Saved();
    final channels = StreamController<List<String>>();
    final bloc = GuideBloc(
      RefreshGuide(store, now: () => DateTime.utc(2026, 1, 3)),
      channels.stream,
    );
    channels.add(['known', 'unknown']);
    await Future<void>.delayed(Duration.zero);
    expect(bloc.state.status.busy, isTrue);
    expect(bloc.state.current.keys, ['known']);
    store.writing.completeError(GuideFailure.unavailable);
    await Future<void>.delayed(Duration.zero);
    expect(bloc.state.status.error, GuideFailure.unavailable);
    expect(bloc.state.current['known']?.title, 'News');
    channels.add(['unknown']);
    await Future<void>.delayed(Duration.zero);
    expect(bloc.state.current, isEmpty);
    await channels.close();
    await bloc.close();
  });
}
