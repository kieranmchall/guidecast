// Private Windows packaging only. Read declarations and GNU objdump -p text.
// Never load the media DLL or evaluate content from the build inputs.
import 'dart:convert';
import 'dart:io';

const _symbol = r'gc_[a-z][a-z0-9]*(?:_[a-z0-9]+)*';

void _require(bool valid) {
  if (!valid) throw const FormatException();
}

// Only the forms used in player_mpv. A new declaration style must be reviewed
// before it can influence the linker definition.
List<String> _symbols(String bindings, String bridge) {
  final dart = RegExp(
    r"\s*@Native<([\w<>]+) Function\(([\w<>, ]+)\)>\(\s*symbol: '("
    '$_symbol'
    r")',?\s*\)\s*external (int|void|double|Pointer<Void>) _[a-z]\w*\("
    r"\s*(?:int|Pointer<(?:Int|Void|Uint8)>) [a-z]\w*"
    r"(?:,\s*(?:int|Pointer<(?:Int|Void|Uint8)>) [a-z]\w*)*,?\s*\);",
  );
  const header = "part of 'engine.dart';";
  _require(bindings.startsWith(header));
  final entries = <String, String>{};
  var offset = header.length;
  while (offset < bindings.length) {
    final match = dart.matchAsPrefix(bindings, offset)!;
    final name = match[3]!;
    _require(!entries.containsKey(name));
    entries[name] = '${match[1]}(${match[2]})';
    offset = match.end;
  }
  _require(entries.isNotEmpty);

  const types = {
    'void': 'Void',
    'int': 'Int',
    'int64_t': 'Int64',
    'double': 'Double',
    'Player *': 'Pointer<Void>',
    'int *': 'Pointer<Int>',
    'uint8_t *': 'Pointer<Uint8>',
    'const uint8_t *': 'Pointer<Uint8>',
  };
  final declaration = RegExp(
    r'^API (int |int64_t |double |void |Player \*)('
    '$_symbol'
    r')\(([^()]+)\) \{$',
  );
  final argument = RegExp(r'^(.+[ *])[a-z][a-z0-9_]*$');
  final api = RegExp(r'\bAPI\b');
  final exported = <String>{};
  for (final line in const LineSplitter().convert(bridge)) {
    if (!api.hasMatch(line) ||
        line == '#define API __attribute__((visibility("default")))')
      continue;
    final match = declaration.firstMatch(line)!;
    final result = types[match[1]!.trim()]!;
    final parameters = match[3]!.split(', ').map((parameter) {
      return types[argument.firstMatch(parameter)![1]!.trim()]!;
    });
    final name = match[2]!;
    _require(
      exported.add(name) &&
          entries[name] == '$result(${parameters.join(', ')})',
    );
  }
  _require(entries.length == exported.length);
  return exported.toList()..sort();
}

// Only headings, counts and addresses have interchangeable column padding.
// Never apply this to DLL names, imported functions or exported symbols.
String _columns(String line) =>
    line.replaceAll(RegExp(r'[ \t]+'), ' ').replaceAll('[ ', '[');

// Binutils before 2.43 omits the column headings and name-table hints.
const _title = '[Ordinal/Name Pointer] Table';

List<String> _rows(List<String> lines, String heading, String? columns) {
  var start = lines.indexOf(heading);
  _require(start >= 0 && start == lines.lastIndexOf(heading));
  start++;
  if (columns != null) _require(_columns(lines[start++]) == columns);
  return lines.skip(start).takeWhile((line) => line.isNotEmpty).toList();
}

// GNU objdump prints one literal space before the exported name. Any
// additional space or tab is part of that name and cannot match our API.
final _modernName = RegExp(
  r'^\[[ \t]*([0-9]+)\] \+base\[[ \t]*([0-9]+)\][ \t]+([0-9a-f]{4}) (\S+)$',
);
final _legacyName = RegExp(r'^\[[ \t]*([0-9]+)\] (\S+)$');

({int index, String? hint, String symbol}) _exportName(
  String row,
  bool modern,
) {
  final entry = (modern ? _modernName : _legacyName).firstMatch(row)!;
  final index = int.parse(entry[1]!);
  if (modern) _require(int.parse(entry[2]!) == index + 1);
  return (
    index: index,
    hint: modern ? entry[3] : null,
    symbol: entry[entry.groupCount]!,
  );
}

// GNU binutils prints both the address and name tables. Require one real
// export per name, with no holes, unnamed ordinals, aliases or forwarders.
void _verify(List<String> expected, List<String> lines) {
  final counts = lines.indexOf('Number in:');
  _require(counts >= 0 && counts == lines.lastIndexOf('Number in:'));
  final count = expected.length;
  for (final (index, label) in [
    'Export Address Table',
    '[Name Pointer/Ordinal] Table',
  ].indexed) {
    final hex = count.toRadixString(16).padLeft(8, '0');
    _require(_columns(lines[counts + 1 + index]) == '$label $hex');
  }

  final modern = lines.contains('$_title -- Ordinal Base 1');
  final addresses = _rows(
    lines,
    'Export Address Table -- Ordinal Base 1',
    modern ? 'Ordinal Address Type' : null,
  );
  final names = _rows(
    lines,
    modern ? '$_title -- Ordinal Base 1' : _title,
    modern ? 'Ordinal Hint Name' : null,
  );
  _require(addresses.length == count && names.length == count);
  final seen = <int>{};
  final address = RegExp(r'^([0-9a-f]{1,8}) Export RVA$');
  for (final (i, name) in expected.indexed) {
    final ordinal = '[$i] +base[${i + 1}] ';
    final row = _columns(addresses[i]);
    _require(row.startsWith(ordinal));
    final value = address.firstMatch(row.substring(ordinal.length))!;
    final rva = int.parse(value[1]!, radix: 16);
    _require(rva != 0 && seen.add(rva));
    final entry = _exportName(names[i], modern);
    _require(entry.index == i && entry.symbol == name);
    if (modern) _require(entry.hint == i.toRadixString(16).padLeft(4, '0'));
  }
}

// The decoder may have unrelated exports. Each function imported by the
// bridge must resolve by its exact name to a non-forwarded decoder address.
void _verifyDecoder(List<String> lines) {
  const separator = '--decoder-exports--';
  final split = lines.indexOf(separator);
  _require(split > 0 && split == lines.lastIndexOf(separator));
  final bridge = lines.sublist(0, split);
  final decoder = lines.sublist(split + 1);
  final modern = decoder.contains('$_title -- Ordinal Base 1');
  final imports = _rows(
    bridge,
    'DLL Name: libmpv-2.dll',
    modern
        ? 'vma: Ordinal Hint Member-Name Bound-To'
        : 'vma: Hint/Ord Member-Name Bound-To',
  );
  // In both formats the imported name follows exactly two literal spaces.
  final member = RegExp(
    modern
        ? r'^[0-9a-f]+[ \t]+<none>[ \t]+[0-9a-f]+  (mpv_[a-z0-9_]+)$'
        : r'^[0-9a-f]+[ \t]+[0-9]+  (mpv_[a-z0-9_]+)$',
  );
  final required = <String>{};
  for (final row in imports) {
    _require(required.add(member.firstMatch(row)![1]!));
  }
  _require(required.contains('mpv_create'));

  final addresses = _rows(
    decoder,
    'Export Address Table -- Ordinal Base 1',
    modern ? 'Ordinal Address Type' : null,
  ).map(_columns).toList();
  final exports = _rows(
    decoder,
    modern ? '$_title -- Ordinal Base 1' : _title,
    modern ? 'Ordinal Hint Name' : null,
  );
  final seen = <String>{};
  for (final row in exports) {
    final entry = _exportName(row, modern);
    _require(seen.add(entry.symbol));
    if (!required.remove(entry.symbol)) continue;
    final i = entry.index;
    final prefix = '[$i] +base[${i + 1}] ';
    final address = addresses.singleWhere((line) => line.startsWith(prefix));
    final rva = RegExp(r'^([0-9a-f]{1,8}) Export RVA$')
        .firstMatch(address.substring(prefix.length))!;
    _require(int.parse(rva[1]!, radix: 16) != 0);
  }
  _require(required.isEmpty);
}

Future<void> main(List<String> arguments) async {
  try {
    final lines = stdin
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .map((line) => line.trimLeft());
    if (arguments.length == 1 && arguments.single == '--verify-decoder') {
      _verifyDecoder(await lines.toList());
      return;
    }
    final bindings = arguments[0], bridge = arguments[1], output = arguments[2];
    final mode = arguments.skip(3);
    final names = _symbols(
      File(bindings).readAsStringSync().trimRight(),
      File(bridge).readAsStringSync(),
    );
    final text =
        "LIBRARY guidecast_mpv\nEXPORTS\n${names.map((name) => '    $name\n').join()}";
    final definition = File(output);
    if (mode.isEmpty) {
      definition.createSync(exclusive: true);
      definition.writeAsStringSync(text);
    } else {
      _require(
        mode.single == '--verify' && definition.readAsStringSync() == text,
      );
      _verify(names, await lines.toList());
    }
  } catch (_) {
    stderr.writeln(
      'Invalid Windows media bridge declarations or export table.',
    );
    exitCode = 1;
  }
}
