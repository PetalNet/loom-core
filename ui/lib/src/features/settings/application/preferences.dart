import "dart:async";

import "package:fast_immutable_collections/fast_immutable_collections.dart";
import "package:flutter/services.dart";
import "package:riverpod_annotation/riverpod_annotation.dart";

import "../../../shared/storage.dart";
import "../../session/application/account.dart";
import "../../session/domain/session.dart";

part "preferences.g.dart";

enum NetworkOption { inAll, icon, colour, notifications, servers }

@Riverpod(keepAlive: true)
class NetworkOptions extends _$NetworkOptions {
  late String _prefix;
  @override
  ISet<NetworkOption> build(Network network) {
    final user = ref.watch(accountProvider).value?.userId();
    _prefix = "network.$user.${network.name}";
    final store = ref.watch(deviceSettingsProvider);
    return {
      for (final option in NetworkOption.values)
        if (store?.getBool("$_prefix.${option.name}") ??
            (option != NetworkOption.servers))
          option,
    }.lock;
  }

  Future<void> change(NetworkOption option, {required bool enabled}) async {
    state = enabled ? state.add(option) : state.remove(option);
    await ref
        .read(deviceSettingsProvider)
        ?.setBool("$_prefix.${option.name}", enabled);
  }
}

@Riverpod(keepAlive: true)
class Preferences extends _$Preferences {
  @override
  ({bool night, bool haptics}) build() => (night: true, haptics: true);
  void themeMode({required bool night}) =>
      state = (night: night, haptics: state.haptics);
  void tactile({required bool haptics}) =>
      state = (night: state.night, haptics: haptics);
  void tick() {
    if (state.haptics) unawaited(HapticFeedback.selectionClick());
  }
}
