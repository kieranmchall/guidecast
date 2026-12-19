part of 'guide_presentation.dart';

typedef _CorrectionState = ({
  String? query,
  int page,
  String? error,
  Object revision,
});

sealed class _Edit {}

final class _Search extends _Edit {
  _Search(this.query, [this.page = MatchPage.start]);
  final String query;
  final int page;
}

final class _Save extends _Edit {
  _Save(this.station, {this.provider = '', this.extra = '', this.channel = ''});
  final Station? station;
  final String provider, extra, channel;
}

final class _CorrectionBloc extends Bloc<_Edit, _CorrectionState> {
  _CorrectionBloc(CorrectSchedule actions, String id)
    : super((
        query: null,
        page: MatchPage.start,
        error: null,
        revision: Object(),
      )) {
    on<_Edit>((event, emit) {
      switch (event) {
        case _Search():
          emit((
            query: event.query,
            page: event.page,
            error: null,
            revision: state.revision,
          ));
        case _Save():
          String? error;
          try {
            actions.save(
              id,
              event.station,
              provider: event.provider,
              extra: event.extra,
              channel: event.channel,
            );
          } on GuideFailure catch (e) {
            error = e == GuideFailure.invalid
                ? 'Enter whole minutes between −1440 and +1440.'
                : 'Station unavailable. Search again.';
          } catch (_) {
            error = 'Could not save. Check local storage.';
          }
          emit((
            query: error == null ? null : state.query,
            page: error == null ? MatchPage.start : state.page,
            error: error,
            revision: error == null ? Object() : state.revision,
          ));
      }
    });
  }
}

class _CorrectionEditor extends StatefulWidget {
  const _CorrectionEditor({
    super.key,
    required this.channel,
    required this.actions,
    required this.at,
    required this.close,
  });
  final GuideChannel channel;
  final CorrectSchedule actions;
  final DateTime at;
  final void Function() close;
  @override
  State<_CorrectionEditor> createState() => _CorrectionStateView();
}

class _CorrectionStateView extends State<_CorrectionEditor> {
  late final _bloc = _CorrectionBloc(widget.actions, widget.channel.id);
  String _query = '', _provider = '', _extra = '', _channel = '';
  final _done = FocusNode(), _result = FocusNode();
  @override
  void dispose() {
    _bloc.close();
    _done.dispose();
    _result.dispose();
    super.dispose();
  }

  String _label(Station station) =>
      '${station.feed == ScheduleFeed.provider ? "Provider" : "Extra"} · ${station.id}';
  @override
  Widget build(
    BuildContext context,
  ) => BlocConsumer<_CorrectionBloc, _CorrectionState>(
    bloc: _bloc,
    listener: (_, state) {
      if (state.query != null && state.error == null) {
        GcFocus.afterLayout(_result);
      } else {
        if (state.error == null) _provider = _extra = _channel = _query = '';
        GcFocus.afterLayout(_done);
      }
    },
    builder: (_, state) {
      final id = widget.channel.id;
      final query = state.query;
      late final ScheduleCorrection rule;
      late final List<MatchPreview> rows;
      try {
        rule = widget.actions.read(id);
        rows = query == null
            ? const []
            : widget.actions.search(
                id,
                query,
                state.page * MatchPage.resultsPerPage,
                widget.at,
              );
      } catch (_) {
        return GcButton(
          label: 'Return to guide',
          onPressed: widget.close,
          autofocus: true,
        );
      }
      final selected = rule.selected;
      final summary = rule.missing
          ? 'Mapped station missing. Choose another station.'
          : selected == null
          ? 'No automatic match. Search both guides.'
          : '${rule.manual == null ? "Automatic" : "Manual"} · ${_label(selected)} · Combined ${signedMinutes(rule.adjustment(selected.feed).inMinutes)} min';
      return GcPanel(
        title: 'Guide for ${widget.channel.label}',
        child: GcForm(
          children: [
            GcGuideActions(
              children: [
                GcButton(
                  label: 'Done',
                  focusNode: _done,
                  autofocus: true,
                  onPressed: widget.close,
                ),
                if (rule.manual != null)
                  GcButton(
                    label: 'Use automatic match',
                    kind: GcButtonKind.secondary,
                    onPressed: () => _bloc.add(_Save(null)),
                  ),
              ],
            ),
            GcStatus(message: summary),
            if (state.error case final message?)
              GcStatus(message: message, kind: GcStatusKind.error),
            GcTextField(
              key: ValueKey(('query', state.revision)),
              label: 'Channel name or ID',
              onChanged: (v) => _query = v,
            ),
            GcButton(
              label: 'Search both guides',
              onPressed: () => _bloc.add(_Search(_query)),
            ),
            if (query != null) ...[
              if (rows.isEmpty)
                const GcStatus(message: 'No matching stations.'),
              if (rows.isNotEmpty)
                GcForm(
                  menu: true,
                  children: [
                    for (final match in rows.take(MatchPage.resultsPerPage))
                      GcForm(
                        key: ValueKey(match.station),
                        children: [
                          GcStatus(
                            message: match.programme == null
                                ? 'No listings in the next day'
                                : '${match.programme!.datedTime} · ${match.programme!.title}',
                          ),
                          GcButton(
                            label:
                                'Use ${match.name == null ? "" : "${match.name} · "}${_label(match.station)}',
                            kind: GcButtonKind.secondary,
                            focusNode: match == rows.first ? _result : null,
                            onPressed: () => _bloc.add(_Save(match.station)),
                          ),
                        ],
                      ),
                  ],
                ),
              GcGuideActions(
                children: [
                  if (state.page > MatchPage.start)
                    GcButton(
                      label: 'Previous stations',
                      onPressed: () => _bloc.add(
                        _Search(query, MatchPage.previous(state.page)),
                      ),
                    ),
                  if (rows.length > MatchPage.resultsPerPage)
                    GcButton(
                      label: 'More stations',
                      onPressed: () =>
                          _bloc.add(_Search(query, MatchPage.next(state.page))),
                    ),
                ],
              ),
            ],
            const GcStatus(
              message: 'Enter signed minutes. Source changes apply to all channels using that guide. Leave a field blank to keep its value.',
            ),
            GcTextField(
              key: ValueKey(('provider', state.revision)),
              label: 'Provider · ${signedMinutes(rule.provider)} min',
              onChanged: (v) => _provider = v,
            ),
            GcTextField(
              key: ValueKey(('extra', state.revision)),
              label: 'Extra · ${signedMinutes(rule.extra)} min',
              onChanged: (v) => _extra = v,
            ),
            GcTextField(
              key: ValueKey(('channel', state.revision)),
              label: 'This channel · ${signedMinutes(rule.channel)} min',
              onChanged: (v) => _channel = v,
            ),
            GcGuideActions(
              children: [
                GcButton(
                  label: 'Apply offsets',
                  onPressed: () => _bloc.add(
                    _Save(
                      rule.manual,
                      provider: _provider,
                      extra: _extra,
                      channel: _channel,
                    ),
                  ),
                ),
                GcButton(
                  label: 'Reset both sources and this channel',
                  kind: GcButtonKind.secondary,
                  onPressed: () => _bloc.add(
                    _Save(rule.manual, provider: '0', extra: '0', channel: '0'),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    },
  );
}
