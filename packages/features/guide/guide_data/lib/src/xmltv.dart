part of '../guide_data.dart';

/// Fixed diagnostic categories only. Never propagate parser exceptions,
/// which can contain untrusted XML or credentials.
enum GuideDataProblem { document, timestamp, limit }

final _stamp = RegExp(
  r'^(\d{4})(\d\d)(\d\d)(\d\d)(\d\d)(\d\d)?(?:\s*(Z|UTC|GMT|([+-])(\d\d):?(\d\d)))?$',
);

DateTime _instant(String text) {
  final parts = _stamp.firstMatch(text.trim());
  if (parts == null) throw GuideDataProblem.timestamp;
  int field(int i) => int.parse(parts[i] ?? '0');
  final date = DateTime.utc(
    field(1),
    field(2),
    field(3),
    field(4),
    field(5),
    field(6),
  );
  if (date.year != field(1) ||
      date.month != field(2) ||
      date.day != field(3) ||
      date.hour != field(4) ||
      date.minute != field(5) ||
      date.second != field(6) ||
      field(9) > 23 ||
      field(10) > 59)
    throw GuideDataProblem.timestamp;
  // Unzoned provider dates use the device's local rules for that date.
  if (parts[7] == null)
    return DateTime(
      date.year,
      date.month,
      date.day,
      date.hour,
      date.minute,
      date.second,
    ).toUtc();
  final offset = Duration(hours: field(9), minutes: field(10));
  return parts[8] == '-' ? date.add(offset) : date.subtract(offset);
}

final class _Xmltv {
  _Xmltv(this._login);
  final SecretEchoCheck _login;
  final pending = <GuideEntry>[];
  final _path = <String>[];
  String? _channel;
  DateTime? _start, _stop;
  final _title = StringBuffer();
  final _description = StringBuffer();
  bool _readingDescription = false, _discardDescription = false;
  bool _oversized = false, _readingTitle = false;
  bool complete = false;

  bool _unsafe(String value) =>
      value.length > 1024 ||
      RegExp(
        r'://|//|[\x00-\x1f]|[?&][^\s=]+=|(?:password|username|token|signature)\s*=',
        caseSensitive: false,
      ).hasMatch(value) ||
      _login.containsCredential(value);

  void accept(XmlEvent event) {
    switch (event) {
      case XmlStartElementEvent():
        if (_path.length >= 32 || complete) throw GuideDataProblem.limit;
        _path.add(event.name);
        String attribute(String name) {
          final matches = event.attributes.where((a) => a.name == name);
          if (matches.length != 1) throw GuideDataProblem.document;
          return matches.single.value.trim();
        }
        // Without a safe, exact identifier there can be no assignment.
        // Discard both the station and any programmes keyed to it.
        String? station(String name) {
          final value = attribute(name);
          if (value.isEmpty || value.length > 512 || _unsafe(value))
            return null;
          return value;
        }
        if (_path.length == 1 && event.name != 'tv') throw GuideFailure.invalid;
        if (_path.length == 2 && event.name == 'channel') {
          _channel = station('id');
          _title.clear();
          _oversized = false;
        }
        if (_path.length == 2 && event.name == 'programme') {
          _channel = station('channel');
          if (_channel != null) {
            _start = _instant(attribute('start'));
            _stop = _instant(attribute('stop'));
            // A zero or reversed span has no place on a timeline.
            // Never guess its duration or advance the last-good clock
            // if every programme was unusable.
            if (!_stop!.isAfter(_start!)) _channel = null;
          }
          _title.clear();
          _description.clear();
          _discardDescription = false;
          _oversized = false;
        }
        if (_path.length == 3 &&
            ((_path[1] == 'programme' && event.name == 'title') ||
                (_path[1] == 'channel' && event.name == 'display-name'))) {
          if (_title.toString().trim().isEmpty) _title.clear();
          _readingTitle = _title.isEmpty && !_oversized;
        }
        if (_path.length == 3 &&
            _path[1] == 'programme' &&
            event.name == 'desc') {
          if (_description.toString().trim().isEmpty) _description.clear();
          _readingDescription = _description.isEmpty && !_discardDescription;
        }
        if (event.isSelfClosing) _end();
      case XmlEndElementEvent():
        _end();
      case XmlTextEvent(:final value) || XmlCDATAEvent(:final value):
        if (_readingDescription &&
            _path.length == 3 &&
            _path[1] == 'programme' &&
            _path.last == 'desc') {
          if (_description.length + value.length > 1024) {
            _discardDescription = true;
            _readingDescription = false;
          } else {
            _description.write(value);
          }
        }
        if (_path.length == 3 &&
            ((_path[1] == 'programme' && _path.last == 'title') ||
                (_path[1] == 'channel' && _path.last == 'display-name'))) {
          if (_readingTitle) {
            if (_title.length + value.length > 1024) {
              _oversized = true;
              _readingTitle = false;
            } else {
              _title.write(value);
            }
          }
        }
      default:
        break;
    }
  }

  void _end() {
    if (_path.length == 2 && _path.last == 'channel' && _channel != null) {
      final label = _title.toString().trim();
      pending.add(
        GuideStation(
          _channel!,
          _oversized || label.isEmpty || _unsafe(label) ? null : label,
        ),
      );
    }
    if (_path.length == 2 && _path.last == 'programme' && _channel != null) {
      final title = _title.toString().trim();
      final description = _description.toString().trim();

      pending.add(
        GuideInterval(
          _channel!,
          _start!,
          _stop!,
          _oversized || title.isEmpty || _unsafe(title) ? 'Programme' : title,
          description:
              _discardDescription || description.isEmpty || _unsafe(description)
              ? null
              : description,
        ),
      );
    }
    _path.removeLast();
    if (_path.isEmpty) complete = true;
  }
}

/// One parser isolate per feed. It sees only the next decompressed chunk
/// once the preceding rows have been accepted by the staging writer.
final class _Events implements Sink<List<XmlEvent>> {
  _Events(this.decoder);
  final _Xmltv decoder;
  int unparsed = 0;
  @override
  void add(List<XmlEvent> events) {
    if (events.isNotEmpty) unparsed = 0;
    for (final event in events) {
      decoder.accept(event);
    }
  }

  @override
  void close() {
    if (!decoder.complete) throw GuideFailure.invalid;
  }
}

Future<void> _decode((SendPort, SecretEchoCheck) input) async {
  final (replies, login) = input;
  final commands = ReceivePort();
  try {
    final decoder = _Xmltv(login);
    final events = _Events(decoder);
    final sink = utf8.decoder.startChunkedConversion(
      XmlEventDecoder(
        validateDocument: true,
        validateNesting: true,
      ).startChunkedConversion(
        const XmlNormalizeEvents().startChunkedConversion(events),
      ),
    );
    replies.send(commands.sendPort);
    await for (final bytes in commands) {
      if (bytes == null) {
        sink.close();
      } else {
        events.unparsed += (bytes as List<int>).length;
        if (events.unparsed > 1024 * 1024) throw GuideDataProblem.limit;
        sink.add(bytes);
      }
      replies.send(decoder.pending);
      decoder.pending.clear();
      if (bytes == null) return;
    }
  } on GuideDataProblem catch (problem) {
    replies.send(problem);
  } catch (_) {
    replies.send(GuideDataProblem.document);
  } finally {
    commands.close();
  }
}

Future<void> _parse(
  Stream<List<int>> bytes,
  SecretEchoCheck login,
  BatchLoad<GuideEntry> tx,
) async {
  final port = ReceivePort();
  final messages = StreamIterator<dynamic>(port);
  final parser = await Isolate.spawn(
    _decode,
    (port.sendPort, login),
    onExit: port.sendPort,
    errorsAreFatal: true,
  );
  try {
    if (!await messages.moveNext() || messages.current is! SendPort)
      throw GuideFailure.invalid;
    final commands = messages.current as SendPort;
    Future<void> process(List<int>? chunk) async {
      commands.send(chunk);
      if (!await messages.moveNext()) throw GuideDataProblem.document;
      if (messages.current case final GuideDataProblem problem) throw problem;
      if (messages.current is! List<GuideEntry>)
        throw GuideDataProblem.document;
      final rows = messages.current as List<GuideEntry>;
      for (var i = 0; i < rows.length; i += GuideLoad.maximum) {
        try {
          await tx.add(
            rows.sublist(i, (i + GuideLoad.maximum).clamp(0, rows.length)),
          );
        } on GuideFailure {
          rethrow;
        } catch (error) {
          throw _stageError(error);
        }
      }
    }

    await for (final chunk in _unpack(bytes)) {
      await process(chunk);
    }
    await process(null);
  } finally {
    parser.kill(priority: Isolate.immediate);
    port.close();
    await messages.cancel();
  }
}
