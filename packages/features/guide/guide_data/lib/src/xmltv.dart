part of '../guide_data.dart';

final _stamp = RegExp(
  r'^(\d{4})(\d\d)(\d\d)(\d\d)(\d\d)(\d\d)?(?:\s*(Z|UTC|GMT|([+-])(\d\d):?(\d\d)))?$',
);

DateTime _instant(String text) {
  final parts = _stamp.firstMatch(text.trim());
  if (parts == null) throw GuideFailure.invalid;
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
    throw GuideFailure.invalid;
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
  final ProviderCredentials _login;
  final pending = <GuideEntry>[];
  final _path = <String>[];
  String? _channel;
  DateTime? _start, _stop;
  final _title = StringBuffer();
  bool complete = false;

  bool _unsafe(String value) =>
      value.length > 1024 ||
      RegExp(
        r'://|//|[\x00-\x1f]|(?:password|username|token|signature)=',
        caseSensitive: false,
      ).hasMatch(value) ||
      _login.containsCredential(value);

  void accept(XmlEvent event) {
    switch (event) {
      case XmlStartElementEvent():
        if (_path.length >= 32 || complete) throw GuideFailure.invalid;
        _path.add(event.name);
        String attribute(String name) =>
            event.attributes.where((a) => a.name == name).single.value.trim();
        if (_path.length == 1 && event.name != 'tv') throw GuideFailure.invalid;
        if (_path.length == 2 && event.name == 'channel') {
          final id = attribute('id');
          if (_unsafe(id)) throw GuideFailure.invalid;
          pending.add(GuideStation(id));
        }
        if (_path.length == 2 && event.name == 'programme') {
          _channel = attribute('channel');
          if (_unsafe(_channel!)) throw GuideFailure.invalid;
          _start = _instant(attribute('start'));
          _stop = _instant(attribute('stop'));
          _title.clear();
        }
        if (event.isSelfClosing) _end();
      case XmlEndElementEvent():
        _end();
      case XmlTextEvent(:final value) || XmlCDATAEvent(:final value):
        if (_path.length == 3 &&
            _path[1] == 'programme' &&
            _path.last == 'title') {
          if (_title.length + value.length > 1024) throw GuideFailure.invalid;
          _title.write(value);
        }
      default:
        break;
    }
  }

  void _end() {
    if (_path.length == 2 && _path.last == 'programme') {
      final title = _title.toString().trim();
      if (title.isEmpty) throw GuideFailure.invalid;
      pending.add(
        GuideInterval(
          _channel!,
          _start!,
          _stop!,
          _unsafe(title) ? 'Programme' : title,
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

Future<void> _decode((SendPort, ProviderCredentials) input) async {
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
        if (events.unparsed > 1024 * 1024) throw GuideFailure.invalid;
        sink.add(bytes);
      }
      replies.send(decoder.pending);
      decoder.pending.clear();
      if (bytes == null) return;
    }
  } catch (_) {
    replies.send(GuideFailure.invalid);
  } finally {
    commands.close();
  }
}

Future<void> _parse(
  Stream<List<int>> bytes,
  ProviderCredentials login,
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
      if (!await messages.moveNext() || messages.current is! List<GuideEntry>)
        throw GuideFailure.invalid;
      final rows = messages.current as List<GuideEntry>;
      for (var i = 0; i < rows.length; i += GuideLoad.maximum) {
        await tx.add(
          rows.sublist(i, (i + GuideLoad.maximum).clamp(0, rows.length)),
        );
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
