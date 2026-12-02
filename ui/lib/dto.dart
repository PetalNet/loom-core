class E2eeStatus {
  final String deviceId;
  final String recovery;
  final String backup;
  final bool crossSigningComplete;
  final bool deviceVerified;

  const E2eeStatus({
    required this.deviceId,
    required this.recovery,
    required this.backup,
    required this.crossSigningComplete,
    required this.deviceVerified,
  });

  @override
  int get hashCode =>
      deviceId.hashCode ^
      recovery.hashCode ^
      backup.hashCode ^
      crossSigningComplete.hashCode ^
      deviceVerified.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is E2eeStatus &&
          runtimeType == other.runtimeType &&
          deviceId == other.deviceId &&
          recovery == other.recovery &&
          backup == other.backup &&
          crossSigningComplete == other.crossSigningComplete &&
          deviceVerified == other.deviceVerified;
}

class RoomSummary {
  final String id;
  final String name;
  final String? lastSender;
  final String? lastMessage;
  final BigInt? lastTs;
  final BigInt unread;
  final bool encrypted;

  const RoomSummary({
    required this.id,
    required this.name,
    this.lastSender,
    this.lastMessage,
    this.lastTs,
    required this.unread,
    required this.encrypted,
  });

  @override
  int get hashCode =>
      id.hashCode ^
      name.hashCode ^
      lastSender.hashCode ^
      lastMessage.hashCode ^
      lastTs.hashCode ^
      unread.hashCode ^
      encrypted.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RoomSummary &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          name == other.name &&
          lastSender == other.lastSender &&
          lastMessage == other.lastMessage &&
          lastTs == other.lastTs &&
          unread == other.unread &&
          encrypted == other.encrypted;
}

class TimelineEntry {
  final String id;
  final String sender;
  final String? senderName;
  final String body;
  final BigInt ts;
  final bool isOwn;
  final String kind;
  final String? sendState;

  const TimelineEntry({
    required this.id,
    required this.sender,
    this.senderName,
    required this.body,
    required this.ts,
    required this.isOwn,
    required this.kind,
    this.sendState,
  });

  @override
  int get hashCode =>
      id.hashCode ^
      sender.hashCode ^
      senderName.hashCode ^
      body.hashCode ^
      ts.hashCode ^
      isOwn.hashCode ^
      kind.hashCode ^
      sendState.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TimelineEntry &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          sender == other.sender &&
          senderName == other.senderName &&
          body == other.body &&
          ts == other.ts &&
          isOwn == other.isOwn &&
          kind == other.kind &&
          sendState == other.sendState;
}
