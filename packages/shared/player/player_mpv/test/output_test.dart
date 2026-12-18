import 'package:flutter_test/flutter_test.dart';
import 'package:player_mpv/player_mpv.dart';

void main() {
  test('renderer fallback causes have distinct stable diagnostics', () {
    expect(VideoOutput.gpu.code, isNull);
    expect(VideoOutput.noRegistry.code, 'VIDEO-REGISTRY');
    expect(VideoOutput.noGraphicsContext.code, 'VIDEO-CONTEXT');
    expect(VideoOutput.registrationFailed.code, 'VIDEO-TEXTURE');
    expect(VideoOutput.rendererUnavailable.code, 'VIDEO-RENDERER');
    expect(VideoOutput.surfaceUnavailable.code, 'VIDEO-SURFACE');
    expect(VideoOutput.renderFailed.code, 'VIDEO-DRAW');
    expect(
      VideoOutput.values.map((v) => v.nativeValue).toSet(),
      hasLength(VideoOutput.values.length),
    );
  });
}
