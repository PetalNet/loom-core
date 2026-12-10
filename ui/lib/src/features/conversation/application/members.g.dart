// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'members.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// A room's members, for mentions, the header and reader names (#34). A
/// failed fetch is no one, as before: names fall back to what messages say.

@ProviderFor(roomMembers)
final roomMembersProvider = RoomMembersFamily._();

/// A room's members, for mentions, the header and reader names (#34). A
/// failed fetch is no one, as before: names fall back to what messages say.

final class RoomMembersProvider
    extends
        $FunctionalProvider<
          AsyncValue<IList<Typer>>,
          IList<Typer>,
          FutureOr<IList<Typer>>
        >
    with $FutureModifier<IList<Typer>>, $FutureProvider<IList<Typer>> {
  /// A room's members, for mentions, the header and reader names (#34). A
  /// failed fetch is no one, as before: names fall back to what messages say.
  RoomMembersProvider._({
    required RoomMembersFamily super.from,
    required (LoomSession, String) super.argument,
  }) : super(
         retry: null,
         name: r'roomMembersProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$roomMembersHash();

  @override
  String toString() {
    return r'roomMembersProvider'
        ''
        '$argument';
  }

  @$internal
  @override
  $FutureProviderElement<IList<Typer>> $createElement(
    $ProviderPointer pointer,
  ) => $FutureProviderElement(pointer);

  @override
  FutureOr<IList<Typer>> create(Ref ref) {
    final argument = this.argument as (LoomSession, String);
    return roomMembers(ref, argument.$1, argument.$2);
  }

  @override
  bool operator ==(Object other) {
    return other is RoomMembersProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$roomMembersHash() => r'7efbd1afa40836fcb873756c54df0282ad7011c7';

/// A room's members, for mentions, the header and reader names (#34). A
/// failed fetch is no one, as before: names fall back to what messages say.

final class RoomMembersFamily extends $Family
    with
        $FunctionalFamilyOverride<
          FutureOr<IList<Typer>>,
          (LoomSession, String)
        > {
  RoomMembersFamily._()
    : super(
        retry: null,
        name: r'roomMembersProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// A room's members, for mentions, the header and reader names (#34). A
  /// failed fetch is no one, as before: names fall back to what messages say.

  RoomMembersProvider call(LoomSession session, String roomId) =>
      RoomMembersProvider._(argument: (session, roomId), from: this);

  @override
  String toString() => r'roomMembersProvider';
}
