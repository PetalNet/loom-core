import "package:riverpod_annotation/riverpod_annotation.dart";

import "../../../shared/provider_utils.dart";
import "../domain/session.dart";
import "account.dart";

part "sync.g.dart";

@Riverpod(retry: noRetry)
Stream<String> syncStatus(Ref ref, LoomSession session) {
  ref.retainSession(session);
  return session.startSync();
}
