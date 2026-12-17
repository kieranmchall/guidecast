import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

Future<void> main(List<String> args) => build(args, (input, output) async {
  if (!input.config.buildCodeAssets || input.config.code.targetOS != OS.macOS) {
    return;
  }
  await CBuilder.library(
    name: 'guidecast_keychain',
    assetName: 'vault_platform.dart',
    sources: ['src/keychain.m'],
    frameworks: ['Foundation', 'Security'],
    flags: ['-fobjc-arc'],
    language: Language.objectiveC,
  ).run(input: input, output: output);
});
