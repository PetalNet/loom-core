// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file
// ignore_for_file: type=lint, type=warning, deprecated_member_use, deprecated_member_use_from_same_package
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'loom.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// dart format off
T _$identity<T>(T value) => value;
/// @nodoc
mixin _$PushPreview {





@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is PushPreview);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'PushPreview()';
}


}

/// @nodoc
class $PushPreviewCopyWith<$Res>  {
$PushPreviewCopyWith(PushPreview _, $Res Function(PushPreview) __);
}


/// Adds pattern-matching-related methods to [PushPreview].
extension PushPreviewPatterns on PushPreview {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( PushPreview_Message value)?  message,TResult Function( PushPreview_Filtered value)?  filtered,TResult Function( PushPreview_Redacted value)?  redacted,TResult Function( PushPreview_NotFound value)?  notFound,required TResult orElse(),}){
final _that = this;
switch (_that) {
case PushPreview_Message() when message != null:
return message(_that);case PushPreview_Filtered() when filtered != null:
return filtered(_that);case PushPreview_Redacted() when redacted != null:
return redacted(_that);case PushPreview_NotFound() when notFound != null:
return notFound(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( PushPreview_Message value)  message,required TResult Function( PushPreview_Filtered value)  filtered,required TResult Function( PushPreview_Redacted value)  redacted,required TResult Function( PushPreview_NotFound value)  notFound,}){
final _that = this;
switch (_that) {
case PushPreview_Message():
return message(_that);case PushPreview_Filtered():
return filtered(_that);case PushPreview_Redacted():
return redacted(_that);case PushPreview_NotFound():
return notFound(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( PushPreview_Message value)?  message,TResult? Function( PushPreview_Filtered value)?  filtered,TResult? Function( PushPreview_Redacted value)?  redacted,TResult? Function( PushPreview_NotFound value)?  notFound,}){
final _that = this;
switch (_that) {
case PushPreview_Message() when message != null:
return message(_that);case PushPreview_Filtered() when filtered != null:
return filtered(_that);case PushPreview_Redacted() when redacted != null:
return redacted(_that);case PushPreview_NotFound() when notFound != null:
return notFound(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( String room,  String sender,  String senderId,  String? senderAvatar,  String? roomAvatar,  String? body,  String? image,  bool isDirect,  BigInt ts)?  message,TResult Function()?  filtered,TResult Function()?  redacted,TResult Function()?  notFound,required TResult orElse(),}) {final _that = this;
switch (_that) {
case PushPreview_Message() when message != null:
return message(_that.room,_that.sender,_that.senderId,_that.senderAvatar,_that.roomAvatar,_that.body,_that.image,_that.isDirect,_that.ts);case PushPreview_Filtered() when filtered != null:
return filtered();case PushPreview_Redacted() when redacted != null:
return redacted();case PushPreview_NotFound() when notFound != null:
return notFound();case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( String room,  String sender,  String senderId,  String? senderAvatar,  String? roomAvatar,  String? body,  String? image,  bool isDirect,  BigInt ts)  message,required TResult Function()  filtered,required TResult Function()  redacted,required TResult Function()  notFound,}) {final _that = this;
switch (_that) {
case PushPreview_Message():
return message(_that.room,_that.sender,_that.senderId,_that.senderAvatar,_that.roomAvatar,_that.body,_that.image,_that.isDirect,_that.ts);case PushPreview_Filtered():
return filtered();case PushPreview_Redacted():
return redacted();case PushPreview_NotFound():
return notFound();}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( String room,  String sender,  String senderId,  String? senderAvatar,  String? roomAvatar,  String? body,  String? image,  bool isDirect,  BigInt ts)?  message,TResult? Function()?  filtered,TResult? Function()?  redacted,TResult? Function()?  notFound,}) {final _that = this;
switch (_that) {
case PushPreview_Message() when message != null:
return message(_that.room,_that.sender,_that.senderId,_that.senderAvatar,_that.roomAvatar,_that.body,_that.image,_that.isDirect,_that.ts);case PushPreview_Filtered() when filtered != null:
return filtered();case PushPreview_Redacted() when redacted != null:
return redacted();case PushPreview_NotFound() when notFound != null:
return notFound();case _:
  return null;

}
}

}

/// @nodoc


class PushPreview_Message extends PushPreview {
  const PushPreview_Message({required this.room, required this.sender, required this.senderId, this.senderAvatar, this.roomAvatar, this.body, this.image, required this.isDirect, required this.ts}): super._();
  

 final  String room;
 final  String sender;
 final  String senderId;
/// `MediaSource` JSON for `media_bytes`.
 final  String? senderAvatar;
 final  String? roomAvatar;
/// A photo's caption, or "📷 Photo" when it has none.
 final  String? body;
/// A photo's thumbnail as `MediaSource` JSON for `media_bytes`.
 final  String? image;
 final  bool isDirect;
 final  BigInt ts;

/// Create a copy of PushPreview
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$PushPreview_MessageCopyWith<PushPreview_Message> get copyWith => _$PushPreview_MessageCopyWithImpl<PushPreview_Message>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is PushPreview_Message&&(identical(other.room, room) || other.room == room)&&(identical(other.sender, sender) || other.sender == sender)&&(identical(other.senderId, senderId) || other.senderId == senderId)&&(identical(other.senderAvatar, senderAvatar) || other.senderAvatar == senderAvatar)&&(identical(other.roomAvatar, roomAvatar) || other.roomAvatar == roomAvatar)&&(identical(other.body, body) || other.body == body)&&(identical(other.image, image) || other.image == image)&&(identical(other.isDirect, isDirect) || other.isDirect == isDirect)&&(identical(other.ts, ts) || other.ts == ts));
}


@override
int get hashCode {
    return Object.hash(runtimeType,room,sender,senderId,senderAvatar,roomAvatar,body,image,isDirect,ts);
}

@override
String toString() {
    return 'PushPreview.message(room: $room, sender: $sender, senderId: $senderId, senderAvatar: $senderAvatar, roomAvatar: $roomAvatar, body: $body, image: $image, isDirect: $isDirect, ts: $ts)';
}


}

/// @nodoc
abstract mixin class $PushPreview_MessageCopyWith<$Res> implements $PushPreviewCopyWith<$Res> {
  factory $PushPreview_MessageCopyWith(PushPreview_Message value, $Res Function(PushPreview_Message) _then) = _$PushPreview_MessageCopyWithImpl;
@useResult
$Res call({
 String room, String sender, String senderId, String? senderAvatar, String? roomAvatar, String? body, String? image, bool isDirect, BigInt ts
});




}
/// @nodoc
class _$PushPreview_MessageCopyWithImpl<$Res>
    implements $PushPreview_MessageCopyWith<$Res> {
  _$PushPreview_MessageCopyWithImpl(this._self, this._then);

  final PushPreview_Message _self;
  final $Res Function(PushPreview_Message) _then;

/// Create a copy of PushPreview
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? room = null,Object? sender = null,Object? senderId = null,Object? senderAvatar = freezed,Object? roomAvatar = freezed,Object? body = freezed,Object? image = freezed,Object? isDirect = null,Object? ts = null,}) {
  return _then(PushPreview_Message(
room: null == room ? _self.room : room // ignore: cast_nullable_to_non_nullable
as String,sender: null == sender ? _self.sender : sender // ignore: cast_nullable_to_non_nullable
as String,senderId: null == senderId ? _self.senderId : senderId // ignore: cast_nullable_to_non_nullable
as String,senderAvatar: freezed == senderAvatar ? _self.senderAvatar : senderAvatar // ignore: cast_nullable_to_non_nullable
as String?,roomAvatar: freezed == roomAvatar ? _self.roomAvatar : roomAvatar // ignore: cast_nullable_to_non_nullable
as String?,body: freezed == body ? _self.body : body // ignore: cast_nullable_to_non_nullable
as String?,image: freezed == image ? _self.image : image // ignore: cast_nullable_to_non_nullable
as String?,isDirect: null == isDirect ? _self.isDirect : isDirect // ignore: cast_nullable_to_non_nullable
as bool,ts: null == ts ? _self.ts : ts // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class PushPreview_Filtered extends PushPreview {
  const PushPreview_Filtered(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is PushPreview_Filtered);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'PushPreview.filtered()';
}


}




/// @nodoc


class PushPreview_Redacted extends PushPreview {
  const PushPreview_Redacted(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is PushPreview_Redacted);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'PushPreview.redacted()';
}


}




/// @nodoc


class PushPreview_NotFound extends PushPreview {
  const PushPreview_NotFound(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is PushPreview_NotFound);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'PushPreview.notFound()';
}


}




/// @nodoc
mixin _$TimelineAction {





@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is TimelineAction);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'TimelineAction()';
}


}

/// @nodoc
class $TimelineActionCopyWith<$Res>  {
$TimelineActionCopyWith(TimelineAction _, $Res Function(TimelineAction) __);
}


/// Adds pattern-matching-related methods to [TimelineAction].
extension TimelineActionPatterns on TimelineAction {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( TimelineAction_Edit value)?  edit,TResult Function( TimelineAction_Reply value)?  reply,TResult Function( TimelineAction_Reaction value)?  reaction,TResult Function( TimelineAction_Read value)?  read,TResult Function( TimelineAction_Retry value)?  retry,TResult Function( TimelineAction_Cancel value)?  cancel,TResult Function( TimelineAction_RetryReaction value)?  retryReaction,TResult Function( TimelineAction_RetryEdit value)?  retryEdit,TResult Function( TimelineAction_RetryRedaction value)?  retryRedaction,TResult Function( TimelineAction_Redact value)?  redact,required TResult orElse(),}){
final _that = this;
switch (_that) {
case TimelineAction_Edit() when edit != null:
return edit(_that);case TimelineAction_Reply() when reply != null:
return reply(_that);case TimelineAction_Reaction() when reaction != null:
return reaction(_that);case TimelineAction_Read() when read != null:
return read(_that);case TimelineAction_Retry() when retry != null:
return retry(_that);case TimelineAction_Cancel() when cancel != null:
return cancel(_that);case TimelineAction_RetryReaction() when retryReaction != null:
return retryReaction(_that);case TimelineAction_RetryEdit() when retryEdit != null:
return retryEdit(_that);case TimelineAction_RetryRedaction() when retryRedaction != null:
return retryRedaction(_that);case TimelineAction_Redact() when redact != null:
return redact(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( TimelineAction_Edit value)  edit,required TResult Function( TimelineAction_Reply value)  reply,required TResult Function( TimelineAction_Reaction value)  reaction,required TResult Function( TimelineAction_Read value)  read,required TResult Function( TimelineAction_Retry value)  retry,required TResult Function( TimelineAction_Cancel value)  cancel,required TResult Function( TimelineAction_RetryReaction value)  retryReaction,required TResult Function( TimelineAction_RetryEdit value)  retryEdit,required TResult Function( TimelineAction_RetryRedaction value)  retryRedaction,required TResult Function( TimelineAction_Redact value)  redact,}){
final _that = this;
switch (_that) {
case TimelineAction_Edit():
return edit(_that);case TimelineAction_Reply():
return reply(_that);case TimelineAction_Reaction():
return reaction(_that);case TimelineAction_Read():
return read(_that);case TimelineAction_Retry():
return retry(_that);case TimelineAction_Cancel():
return cancel(_that);case TimelineAction_RetryReaction():
return retryReaction(_that);case TimelineAction_RetryEdit():
return retryEdit(_that);case TimelineAction_RetryRedaction():
return retryRedaction(_that);case TimelineAction_Redact():
return redact(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( TimelineAction_Edit value)?  edit,TResult? Function( TimelineAction_Reply value)?  reply,TResult? Function( TimelineAction_Reaction value)?  reaction,TResult? Function( TimelineAction_Read value)?  read,TResult? Function( TimelineAction_Retry value)?  retry,TResult? Function( TimelineAction_Cancel value)?  cancel,TResult? Function( TimelineAction_RetryReaction value)?  retryReaction,TResult? Function( TimelineAction_RetryEdit value)?  retryEdit,TResult? Function( TimelineAction_RetryRedaction value)?  retryRedaction,TResult? Function( TimelineAction_Redact value)?  redact,}){
final _that = this;
switch (_that) {
case TimelineAction_Edit() when edit != null:
return edit(_that);case TimelineAction_Reply() when reply != null:
return reply(_that);case TimelineAction_Reaction() when reaction != null:
return reaction(_that);case TimelineAction_Read() when read != null:
return read(_that);case TimelineAction_Retry() when retry != null:
return retry(_that);case TimelineAction_Cancel() when cancel != null:
return cancel(_that);case TimelineAction_RetryReaction() when retryReaction != null:
return retryReaction(_that);case TimelineAction_RetryEdit() when retryEdit != null:
return retryEdit(_that);case TimelineAction_RetryRedaction() when retryRedaction != null:
return retryRedaction(_that);case TimelineAction_Redact() when redact != null:
return redact(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( String body)?  edit,TResult Function( String body)?  reply,TResult Function( String key)?  reaction,TResult Function( bool private)?  read,TResult Function()?  retry,TResult Function()?  cancel,TResult Function( String key)?  retryReaction,TResult Function()?  retryEdit,TResult Function()?  retryRedaction,TResult Function( String? reason)?  redact,required TResult orElse(),}) {final _that = this;
switch (_that) {
case TimelineAction_Edit() when edit != null:
return edit(_that.body);case TimelineAction_Reply() when reply != null:
return reply(_that.body);case TimelineAction_Reaction() when reaction != null:
return reaction(_that.key);case TimelineAction_Read() when read != null:
return read(_that.private);case TimelineAction_Retry() when retry != null:
return retry();case TimelineAction_Cancel() when cancel != null:
return cancel();case TimelineAction_RetryReaction() when retryReaction != null:
return retryReaction(_that.key);case TimelineAction_RetryEdit() when retryEdit != null:
return retryEdit();case TimelineAction_RetryRedaction() when retryRedaction != null:
return retryRedaction();case TimelineAction_Redact() when redact != null:
return redact(_that.reason);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( String body)  edit,required TResult Function( String body)  reply,required TResult Function( String key)  reaction,required TResult Function( bool private)  read,required TResult Function()  retry,required TResult Function()  cancel,required TResult Function( String key)  retryReaction,required TResult Function()  retryEdit,required TResult Function()  retryRedaction,required TResult Function( String? reason)  redact,}) {final _that = this;
switch (_that) {
case TimelineAction_Edit():
return edit(_that.body);case TimelineAction_Reply():
return reply(_that.body);case TimelineAction_Reaction():
return reaction(_that.key);case TimelineAction_Read():
return read(_that.private);case TimelineAction_Retry():
return retry();case TimelineAction_Cancel():
return cancel();case TimelineAction_RetryReaction():
return retryReaction(_that.key);case TimelineAction_RetryEdit():
return retryEdit();case TimelineAction_RetryRedaction():
return retryRedaction();case TimelineAction_Redact():
return redact(_that.reason);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( String body)?  edit,TResult? Function( String body)?  reply,TResult? Function( String key)?  reaction,TResult? Function( bool private)?  read,TResult? Function()?  retry,TResult? Function()?  cancel,TResult? Function( String key)?  retryReaction,TResult? Function()?  retryEdit,TResult? Function()?  retryRedaction,TResult? Function( String? reason)?  redact,}) {final _that = this;
switch (_that) {
case TimelineAction_Edit() when edit != null:
return edit(_that.body);case TimelineAction_Reply() when reply != null:
return reply(_that.body);case TimelineAction_Reaction() when reaction != null:
return reaction(_that.key);case TimelineAction_Read() when read != null:
return read(_that.private);case TimelineAction_Retry() when retry != null:
return retry();case TimelineAction_Cancel() when cancel != null:
return cancel();case TimelineAction_RetryReaction() when retryReaction != null:
return retryReaction(_that.key);case TimelineAction_RetryEdit() when retryEdit != null:
return retryEdit();case TimelineAction_RetryRedaction() when retryRedaction != null:
return retryRedaction();case TimelineAction_Redact() when redact != null:
return redact(_that.reason);case _:
  return null;

}
}

}

/// @nodoc


class TimelineAction_Edit extends TimelineAction {
  const TimelineAction_Edit({required this.body}): super._();
  

 final  String body;

/// Create a copy of TimelineAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$TimelineAction_EditCopyWith<TimelineAction_Edit> get copyWith => _$TimelineAction_EditCopyWithImpl<TimelineAction_Edit>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is TimelineAction_Edit&&(identical(other.body, body) || other.body == body));
}


@override
int get hashCode {
    return Object.hash(runtimeType,body);
}

@override
String toString() {
    return 'TimelineAction.edit(body: $body)';
}


}

/// @nodoc
abstract mixin class $TimelineAction_EditCopyWith<$Res> implements $TimelineActionCopyWith<$Res> {
  factory $TimelineAction_EditCopyWith(TimelineAction_Edit value, $Res Function(TimelineAction_Edit) _then) = _$TimelineAction_EditCopyWithImpl;
@useResult
$Res call({
 String body
});




}
/// @nodoc
class _$TimelineAction_EditCopyWithImpl<$Res>
    implements $TimelineAction_EditCopyWith<$Res> {
  _$TimelineAction_EditCopyWithImpl(this._self, this._then);

  final TimelineAction_Edit _self;
  final $Res Function(TimelineAction_Edit) _then;

/// Create a copy of TimelineAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? body = null,}) {
  return _then(TimelineAction_Edit(
body: null == body ? _self.body : body // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class TimelineAction_Reply extends TimelineAction {
  const TimelineAction_Reply({required this.body}): super._();
  

 final  String body;

/// Create a copy of TimelineAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$TimelineAction_ReplyCopyWith<TimelineAction_Reply> get copyWith => _$TimelineAction_ReplyCopyWithImpl<TimelineAction_Reply>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is TimelineAction_Reply&&(identical(other.body, body) || other.body == body));
}


@override
int get hashCode {
    return Object.hash(runtimeType,body);
}

@override
String toString() {
    return 'TimelineAction.reply(body: $body)';
}


}

/// @nodoc
abstract mixin class $TimelineAction_ReplyCopyWith<$Res> implements $TimelineActionCopyWith<$Res> {
  factory $TimelineAction_ReplyCopyWith(TimelineAction_Reply value, $Res Function(TimelineAction_Reply) _then) = _$TimelineAction_ReplyCopyWithImpl;
@useResult
$Res call({
 String body
});




}
/// @nodoc
class _$TimelineAction_ReplyCopyWithImpl<$Res>
    implements $TimelineAction_ReplyCopyWith<$Res> {
  _$TimelineAction_ReplyCopyWithImpl(this._self, this._then);

  final TimelineAction_Reply _self;
  final $Res Function(TimelineAction_Reply) _then;

/// Create a copy of TimelineAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? body = null,}) {
  return _then(TimelineAction_Reply(
body: null == body ? _self.body : body // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class TimelineAction_Reaction extends TimelineAction {
  const TimelineAction_Reaction({required this.key}): super._();
  

 final  String key;

/// Create a copy of TimelineAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$TimelineAction_ReactionCopyWith<TimelineAction_Reaction> get copyWith => _$TimelineAction_ReactionCopyWithImpl<TimelineAction_Reaction>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is TimelineAction_Reaction&&(identical(other.key, key) || other.key == key));
}


@override
int get hashCode {
    return Object.hash(runtimeType,key);
}

@override
String toString() {
    return 'TimelineAction.reaction(key: $key)';
}


}

/// @nodoc
abstract mixin class $TimelineAction_ReactionCopyWith<$Res> implements $TimelineActionCopyWith<$Res> {
  factory $TimelineAction_ReactionCopyWith(TimelineAction_Reaction value, $Res Function(TimelineAction_Reaction) _then) = _$TimelineAction_ReactionCopyWithImpl;
@useResult
$Res call({
 String key
});




}
/// @nodoc
class _$TimelineAction_ReactionCopyWithImpl<$Res>
    implements $TimelineAction_ReactionCopyWith<$Res> {
  _$TimelineAction_ReactionCopyWithImpl(this._self, this._then);

  final TimelineAction_Reaction _self;
  final $Res Function(TimelineAction_Reaction) _then;

/// Create a copy of TimelineAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? key = null,}) {
  return _then(TimelineAction_Reaction(
key: null == key ? _self.key : key // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class TimelineAction_Read extends TimelineAction {
  const TimelineAction_Read({required this.private}): super._();
  

 final  bool private;

/// Create a copy of TimelineAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$TimelineAction_ReadCopyWith<TimelineAction_Read> get copyWith => _$TimelineAction_ReadCopyWithImpl<TimelineAction_Read>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is TimelineAction_Read&&(identical(other.private, private) || other.private == private));
}


@override
int get hashCode {
    return Object.hash(runtimeType,private);
}

@override
String toString() {
    return 'TimelineAction.read(private: $private)';
}


}

/// @nodoc
abstract mixin class $TimelineAction_ReadCopyWith<$Res> implements $TimelineActionCopyWith<$Res> {
  factory $TimelineAction_ReadCopyWith(TimelineAction_Read value, $Res Function(TimelineAction_Read) _then) = _$TimelineAction_ReadCopyWithImpl;
@useResult
$Res call({
 bool private
});




}
/// @nodoc
class _$TimelineAction_ReadCopyWithImpl<$Res>
    implements $TimelineAction_ReadCopyWith<$Res> {
  _$TimelineAction_ReadCopyWithImpl(this._self, this._then);

  final TimelineAction_Read _self;
  final $Res Function(TimelineAction_Read) _then;

/// Create a copy of TimelineAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? private = null,}) {
  return _then(TimelineAction_Read(
private: null == private ? _self.private : private // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class TimelineAction_Retry extends TimelineAction {
  const TimelineAction_Retry(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is TimelineAction_Retry);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'TimelineAction.retry()';
}


}




/// @nodoc


class TimelineAction_Cancel extends TimelineAction {
  const TimelineAction_Cancel(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is TimelineAction_Cancel);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'TimelineAction.cancel()';
}


}




/// @nodoc


class TimelineAction_RetryReaction extends TimelineAction {
  const TimelineAction_RetryReaction({required this.key}): super._();
  

 final  String key;

/// Create a copy of TimelineAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$TimelineAction_RetryReactionCopyWith<TimelineAction_RetryReaction> get copyWith => _$TimelineAction_RetryReactionCopyWithImpl<TimelineAction_RetryReaction>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is TimelineAction_RetryReaction&&(identical(other.key, key) || other.key == key));
}


@override
int get hashCode {
    return Object.hash(runtimeType,key);
}

@override
String toString() {
    return 'TimelineAction.retryReaction(key: $key)';
}


}

/// @nodoc
abstract mixin class $TimelineAction_RetryReactionCopyWith<$Res> implements $TimelineActionCopyWith<$Res> {
  factory $TimelineAction_RetryReactionCopyWith(TimelineAction_RetryReaction value, $Res Function(TimelineAction_RetryReaction) _then) = _$TimelineAction_RetryReactionCopyWithImpl;
@useResult
$Res call({
 String key
});




}
/// @nodoc
class _$TimelineAction_RetryReactionCopyWithImpl<$Res>
    implements $TimelineAction_RetryReactionCopyWith<$Res> {
  _$TimelineAction_RetryReactionCopyWithImpl(this._self, this._then);

  final TimelineAction_RetryReaction _self;
  final $Res Function(TimelineAction_RetryReaction) _then;

/// Create a copy of TimelineAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? key = null,}) {
  return _then(TimelineAction_RetryReaction(
key: null == key ? _self.key : key // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class TimelineAction_RetryEdit extends TimelineAction {
  const TimelineAction_RetryEdit(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is TimelineAction_RetryEdit);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'TimelineAction.retryEdit()';
}


}




/// @nodoc


class TimelineAction_RetryRedaction extends TimelineAction {
  const TimelineAction_RetryRedaction(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is TimelineAction_RetryRedaction);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'TimelineAction.retryRedaction()';
}


}




/// @nodoc


class TimelineAction_Redact extends TimelineAction {
  const TimelineAction_Redact({this.reason}): super._();
  

 final  String? reason;

/// Create a copy of TimelineAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$TimelineAction_RedactCopyWith<TimelineAction_Redact> get copyWith => _$TimelineAction_RedactCopyWithImpl<TimelineAction_Redact>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is TimelineAction_Redact&&(identical(other.reason, reason) || other.reason == reason));
}


@override
int get hashCode {
    return Object.hash(runtimeType,reason);
}

@override
String toString() {
    return 'TimelineAction.redact(reason: $reason)';
}


}

/// @nodoc
abstract mixin class $TimelineAction_RedactCopyWith<$Res> implements $TimelineActionCopyWith<$Res> {
  factory $TimelineAction_RedactCopyWith(TimelineAction_Redact value, $Res Function(TimelineAction_Redact) _then) = _$TimelineAction_RedactCopyWithImpl;
@useResult
$Res call({
 String? reason
});




}
/// @nodoc
class _$TimelineAction_RedactCopyWithImpl<$Res>
    implements $TimelineAction_RedactCopyWith<$Res> {
  _$TimelineAction_RedactCopyWithImpl(this._self, this._then);

  final TimelineAction_Redact _self;
  final $Res Function(TimelineAction_Redact) _then;

/// Create a copy of TimelineAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? reason = freezed,}) {
  return _then(TimelineAction_Redact(
reason: freezed == reason ? _self.reason : reason // ignore: cast_nullable_to_non_nullable
as String?,
  ));
}


}

// dart format on
