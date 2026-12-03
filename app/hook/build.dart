import 'package:flutter_rust_bridge_hooks/flutter_rust_bridge_hooks.dart';

void main(List<String> args) async {
  await build(args, (input, output) async {
    // Cargo's dep-info lists the path dependency's sources, not its manifest.
    output.dependencies.add(input.packageRoot.resolve('../core/Cargo.toml'));
    await const FlutterRustBridgeNativeAssetsBuilder(
      cratePath: 'rust',
      extraCargoBuildArgs: ['--locked'],
    ).run(input: input, output: output);
  });
}
