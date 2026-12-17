import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart' show BuildContext, FocusNode;
import 'package:flutter_bloc/flutter_bloc.dart' show BlocBuilder;
import 'package:playback_application/playback_application.dart';
import 'package:playback_domain/playback_domain.dart';

enum _Control { play, reveal, hide, toggle, rewind, forward }

typedef _View = ({MovieProgress progress, bool visible});
const _opening = (
  phase: MoviePhase.loading,
  position: Duration.zero,
  seek: false,
);

final class _MoviePlayer extends Bloc<Object, _View> {
  _MoviePlayer(this.watch, this.item, this.allowed)
    : super((progress: _opening, visible: false)) {
    on<MovieProgress>((progress, emit) {
      emit((progress: progress, visible: state.visible));
    });
    on<_Control>((event, emit) {
      final current = state.progress;
      try {
        switch (event) {
          case _Control.play:
            _subscription?.cancel();
            emit((progress: _opening, visible: false));
            _subscription = watch.start(item, allowed).listen((value) {
              if (!isClosed) add(value);
            });
          case _Control.reveal:
            emit((progress: current, visible: true));
          case _Control.hide:
            emit((progress: current, visible: false));
          case _Control.toggle:
            watch.toggle(current);
          case _Control.rewind:
          case _Control.forward:
            watch.jump(current, event == _Control.forward);
        }
      } catch (_) {
        watch.stop();
        emit((
          progress: (
            phase: MoviePhase.failed,
            position: Duration.zero,
            seek: false,
          ),
          visible: false,
        ));
      }
    });
  }
  final WatchMovie watch;
  final MovieTarget item;
  final bool Function() allowed;
  StreamSubscription<MovieProgress>? _subscription;
  @override
  Future<void> close() async {
    _subscription?.cancel();
    watch.stop();
    await super.close();
  }
}

Future<void> showMovie(
  BuildContext context,
  WatchMovie watch,
  MovieTarget item,
  GcVideoSurface surface,
  bool Function() allowed,
) async {
  final player = _MoviePlayer(watch, item, allowed);
  final picture = FocusNode();
  final primary = FocusNode();
  try {
    player.add(_Control.play);
    await GcTheatre.open(
      context,
      (close) => BlocBuilder<_MoviePlayer, _View>(
        bloc: player,
        builder: (_, view) {
          final progress = view.progress;
          final phase = progress.phase;
          final message = switch (phase) {
            MoviePhase.loading => 'Opening movie…',
            MoviePhase.buffering => 'Buffering…',
            MoviePhase.failed => 'Couldn’t play this movie.',
            MoviePhase.denied => 'Playback unavailable.',
            MoviePhase.ended => 'Movie ended.',
            _ => null,
          };
          final terminal =
              phase == MoviePhase.failed ||
              phase == MoviePhase.denied ||
              phase == MoviePhase.ended;
          void back() {
            if (view.visible && !terminal) {
              player.add(_Control.hide);
              GcFocus.afterLayout(picture);
            } else {
              close();
            }
          }

          return GcBack(
            onBack: back,
            child: GcVideoSlot(
              surface: surface,
              label: 'Show playback controls',
              fullScreen: true,
              focusNode: picture,
              onPressed: () {
                if (!view.visible && message == null) {
                  player.add(_Control.reveal);
                  GcFocus.afterLayout(primary);
                }
              },
              controls: view.visible || message != null
                  ? GcTransportBar(
                      message: message,
                      actions: [
                        if (phase == MoviePhase.failed ||
                            phase == MoviePhase.ended)
                          GcButton(
                            label: phase == MoviePhase.failed
                                ? 'Retry'
                                : 'Replay',
                            autofocus: true,
                            onPressed: () => player.add(_Control.play),
                          ),
                        if (view.visible && !terminal && message == null) ...[
                          GcButton(
                            label: phase == MoviePhase.paused
                                ? 'Resume'
                                : 'Pause',
                            focusNode: primary,
                            onPressed: () => player.add(_Control.toggle),
                          ),
                          if (progress.seek) ...[
                            GcButton(
                              label: 'Back 10 seconds',
                              onPressed: () => player.add(_Control.rewind),
                            ),
                            GcButton(
                              label: 'Forward 10 seconds',
                              onPressed: () => player.add(_Control.forward),
                            ),
                          ],
                        ],
                        GcButton(
                          label: 'Exit playback',
                          kind: GcButtonKind.secondary,
                          onPressed: close,
                        ),
                      ],
                    )
                  : null,
            ),
          );
        },
      ),
    );
  } finally {
    await player.close();
    picture.dispose();
    primary.dispose();
  }
}
