// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file
// ignore_for_file: type=lint, type=warning, deprecated_member_use, deprecated_member_use_from_same_package
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'inbox_view.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// dart format off
T _$identity<T>(T value) => value;
/// @nodoc
mixin _$InboxFilter {

/// Search, Chats and Channels are the bar's three destinations (#386).
 String get tab;/// In the panel beside the rail, which has the pins: here they are rows
/// among the others.
 bool get panel;/// Which of Chats' views shows (#242).
 ChatsView get view;/// Search looks everywhere, with one filter of its own for the bridges'
/// chats, which no view lists.
 String get folder; String get query;/// Search's login, by its scope.
 String? get account;
/// Create a copy of InboxFilter
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$InboxFilterCopyWith<InboxFilter> get copyWith => _$InboxFilterCopyWithImpl<InboxFilter>(this as InboxFilter, _$identity);



@override
bool operator ==(Object other) {
  final _this = this as InboxFilter;
  return identical(this, other) || (other.runtimeType == runtimeType&&other is InboxFilter&&(identical(other.tab, _this.tab) || other.tab == _this.tab)&&(identical(other.panel, _this.panel) || other.panel == _this.panel)&&(identical(other.view, _this.view) || other.view == _this.view)&&(identical(other.folder, _this.folder) || other.folder == _this.folder)&&(identical(other.query, _this.query) || other.query == _this.query)&&(identical(other.account, _this.account) || other.account == _this.account));
}


@override
int get hashCode {
  final _this = this as InboxFilter;
  return Object.hash(runtimeType,_this.tab,_this.panel,_this.view,_this.folder,_this.query,_this.account);
}

@override
String toString() {
  final _this = this as InboxFilter;
  return 'InboxFilter(tab: ${_this.tab}, panel: ${_this.panel}, view: ${_this.view}, folder: ${_this.folder}, query: ${_this.query}, account: ${_this.account})';
}


}

/// @nodoc
abstract mixin class $InboxFilterCopyWith<$Res>  {
  factory $InboxFilterCopyWith(InboxFilter value, $Res Function(InboxFilter) _then) = _$InboxFilterCopyWithImpl;
@useResult
$Res call({
 String tab, bool panel, ChatsView view, String folder, String query, String? account
});




}
/// @nodoc
class _$InboxFilterCopyWithImpl<$Res>
    implements $InboxFilterCopyWith<$Res> {
  _$InboxFilterCopyWithImpl(this._self, this._then);

  final InboxFilter _self;
  final $Res Function(InboxFilter) _then;

/// Create a copy of InboxFilter
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') @override $Res call({Object? tab = null,Object? panel = null,Object? view = null,Object? folder = null,Object? query = null,Object? account = freezed,}) {
  return _then(InboxFilter(
tab: null == tab ? _self.tab : tab // ignore: cast_nullable_to_non_nullable
as String,panel: null == panel ? _self.panel : panel // ignore: cast_nullable_to_non_nullable
as bool,view: null == view ? _self.view : view // ignore: cast_nullable_to_non_nullable
as ChatsView,folder: null == folder ? _self.folder : folder // ignore: cast_nullable_to_non_nullable
as String,query: null == query ? _self.query : query // ignore: cast_nullable_to_non_nullable
as String,account: freezed == account ? _self.account : account // ignore: cast_nullable_to_non_nullable
as String?,
  ));
}

}


/// Adds pattern-matching-related methods to [InboxFilter].
extension InboxFilterPatterns on InboxFilter {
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

@optionalTypeArgs TResult maybeMap<TResult extends Object?>(TResult Function( _InboxFilter value)?  $default,{required TResult orElse(),}){
final _that = this;
switch (_that) {
case _InboxFilter() when $default != null:
return $default(_that);case _:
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

@optionalTypeArgs TResult map<TResult extends Object?>(TResult Function( _InboxFilter value)  $default,){
final _that = this;
switch (_that) {
case _InboxFilter():
return $default(_that);case _:
  throw StateError('Unexpected subclass');

}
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

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>(TResult? Function( _InboxFilter value)?  $default,){
final _that = this;
switch (_that) {
case _InboxFilter() when $default != null:
return $default(_that);case _:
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

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>(TResult Function( String tab,  bool panel,  ChatsView view,  String folder,  String query,  String? account)?  $default,{required TResult orElse(),}) {final _that = this;
switch (_that) {
case _InboxFilter() when $default != null:
return $default(_that.tab,_that.panel,_that.view,_that.folder,_that.query,_that.account);case _:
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

@optionalTypeArgs TResult when<TResult extends Object?>(TResult Function( String tab,  bool panel,  ChatsView view,  String folder,  String query,  String? account)  $default,) {final _that = this;
switch (_that) {
case _InboxFilter():
return $default(_that.tab,_that.panel,_that.view,_that.folder,_that.query,_that.account);case _:
  throw StateError('Unexpected subclass');

}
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

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>(TResult? Function( String tab,  bool panel,  ChatsView view,  String folder,  String query,  String? account)?  $default,) {final _that = this;
switch (_that) {
case _InboxFilter() when $default != null:
return $default(_that.tab,_that.panel,_that.view,_that.folder,_that.query,_that.account);case _:
  return null;

}
}

}

/// @nodoc


class _InboxFilter extends InboxFilter {
  const _InboxFilter({required this.tab, this.panel = false, this.view = ChatsView.recent, this.folder = "All", this.query = "", this.account}): super._();
  

/// Search, Chats and Channels are the bar's three destinations (#386).
@override final  String tab;
/// In the panel beside the rail, which has the pins: here they are rows
/// among the others.
@override@JsonKey() final  bool panel;
/// Which of Chats' views shows (#242).
@override@JsonKey() final  ChatsView view;
/// Search looks everywhere, with one filter of its own for the bridges'
/// chats, which no view lists.
@override@JsonKey() final  String folder;
@override@JsonKey() final  String query;
/// Search's login, by its scope.
@override final  String? account;

/// Create a copy of InboxFilter
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
_$InboxFilterCopyWith<_InboxFilter> get copyWith => __$InboxFilterCopyWithImpl<_InboxFilter>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is _InboxFilter&&(identical(other.tab, tab) || other.tab == tab)&&(identical(other.panel, panel) || other.panel == panel)&&(identical(other.view, view) || other.view == view)&&(identical(other.folder, folder) || other.folder == folder)&&(identical(other.query, query) || other.query == query)&&(identical(other.account, account) || other.account == account));
}


@override
int get hashCode {
    return Object.hash(runtimeType,tab,panel,view,folder,query,account);
}

@override
String toString() {
    return 'InboxFilter(tab: $tab, panel: $panel, view: $view, folder: $folder, query: $query, account: $account)';
}


}

/// @nodoc
abstract mixin class _$InboxFilterCopyWith<$Res> implements $InboxFilterCopyWith<$Res> {
  factory _$InboxFilterCopyWith(_InboxFilter value, $Res Function(_InboxFilter) _then) = __$InboxFilterCopyWithImpl;
@override @useResult
$Res call({
 String tab, bool panel, ChatsView view, String folder, String query, String? account
});




}
/// @nodoc
class __$InboxFilterCopyWithImpl<$Res>
    implements _$InboxFilterCopyWith<$Res> {
  __$InboxFilterCopyWithImpl(this._self, this._then);

  final _InboxFilter _self;
  final $Res Function(_InboxFilter) _then;

/// Create a copy of InboxFilter
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? tab = null,Object? panel = null,Object? view = null,Object? folder = null,Object? query = null,Object? account = freezed,}) {
  return _then(_InboxFilter(
tab: null == tab ? _self.tab : tab // ignore: cast_nullable_to_non_nullable
as String,panel: null == panel ? _self.panel : panel // ignore: cast_nullable_to_non_nullable
as bool,view: null == view ? _self.view : view // ignore: cast_nullable_to_non_nullable
as ChatsView,folder: null == folder ? _self.folder : folder // ignore: cast_nullable_to_non_nullable
as String,query: null == query ? _self.query : query // ignore: cast_nullable_to_non_nullable
as String,account: freezed == account ? _self.account : account // ignore: cast_nullable_to_non_nullable
as String?,
  ));
}


}

/// @nodoc
mixin _$InboxEntry {

/// The chat as the filter shows it.
 ThreadRow get row;/// The complete person: a login's filter narrows the row, and opening or
/// pinning it still means the full contact.
 ThreadRow get full;
/// Create a copy of InboxEntry
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$InboxEntryCopyWith<InboxEntry> get copyWith => _$InboxEntryCopyWithImpl<InboxEntry>(this as InboxEntry, _$identity);



@override
bool operator ==(Object other) {
  final _this = this as InboxEntry;
  return identical(this, other) || (other.runtimeType == runtimeType&&other is InboxEntry&&(identical(other.row, _this.row) || other.row == _this.row)&&(identical(other.full, _this.full) || other.full == _this.full));
}


@override
int get hashCode {
  final _this = this as InboxEntry;
  return Object.hash(runtimeType,_this.row,_this.full);
}

@override
String toString() {
  final _this = this as InboxEntry;
  return 'InboxEntry(row: ${_this.row}, full: ${_this.full})';
}


}

/// @nodoc
abstract mixin class $InboxEntryCopyWith<$Res>  {
  factory $InboxEntryCopyWith(InboxEntry value, $Res Function(InboxEntry) _then) = _$InboxEntryCopyWithImpl;
@useResult
$Res call({
 ThreadRow row, ThreadRow full
});


$ThreadRowCopyWith<$Res> get row;$ThreadRowCopyWith<$Res> get full;

}
/// @nodoc
class _$InboxEntryCopyWithImpl<$Res>
    implements $InboxEntryCopyWith<$Res> {
  _$InboxEntryCopyWithImpl(this._self, this._then);

  final InboxEntry _self;
  final $Res Function(InboxEntry) _then;

/// Create a copy of InboxEntry
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') @override $Res call({Object? row = null,Object? full = null,}) {
  return _then(InboxEntry(
row: null == row ? _self.row : row // ignore: cast_nullable_to_non_nullable
as ThreadRow,full: null == full ? _self.full : full // ignore: cast_nullable_to_non_nullable
as ThreadRow,
  ));
}
/// Create a copy of InboxEntry
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$ThreadRowCopyWith<$Res> get row {
  
  return $ThreadRowCopyWith<$Res>(_self.row, (value) {
    return _then(_self.copyWith(row: value));
  });
}/// Create a copy of InboxEntry
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$ThreadRowCopyWith<$Res> get full {
  
  return $ThreadRowCopyWith<$Res>(_self.full, (value) {
    return _then(_self.copyWith(full: value));
  });
}
}


/// Adds pattern-matching-related methods to [InboxEntry].
extension InboxEntryPatterns on InboxEntry {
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

@optionalTypeArgs TResult maybeMap<TResult extends Object?>(TResult Function( _InboxEntry value)?  $default,{required TResult orElse(),}){
final _that = this;
switch (_that) {
case _InboxEntry() when $default != null:
return $default(_that);case _:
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

@optionalTypeArgs TResult map<TResult extends Object?>(TResult Function( _InboxEntry value)  $default,){
final _that = this;
switch (_that) {
case _InboxEntry():
return $default(_that);case _:
  throw StateError('Unexpected subclass');

}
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

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>(TResult? Function( _InboxEntry value)?  $default,){
final _that = this;
switch (_that) {
case _InboxEntry() when $default != null:
return $default(_that);case _:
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

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>(TResult Function( ThreadRow row,  ThreadRow full)?  $default,{required TResult orElse(),}) {final _that = this;
switch (_that) {
case _InboxEntry() when $default != null:
return $default(_that.row,_that.full);case _:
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

@optionalTypeArgs TResult when<TResult extends Object?>(TResult Function( ThreadRow row,  ThreadRow full)  $default,) {final _that = this;
switch (_that) {
case _InboxEntry():
return $default(_that.row,_that.full);case _:
  throw StateError('Unexpected subclass');

}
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

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>(TResult? Function( ThreadRow row,  ThreadRow full)?  $default,) {final _that = this;
switch (_that) {
case _InboxEntry() when $default != null:
return $default(_that.row,_that.full);case _:
  return null;

}
}

}

/// @nodoc


class _InboxEntry extends InboxEntry {
  const _InboxEntry({required this.row, required this.full}): super._();
  

/// The chat as the filter shows it.
@override final  ThreadRow row;
/// The complete person: a login's filter narrows the row, and opening or
/// pinning it still means the full contact.
@override final  ThreadRow full;

/// Create a copy of InboxEntry
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
_$InboxEntryCopyWith<_InboxEntry> get copyWith => __$InboxEntryCopyWithImpl<_InboxEntry>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is _InboxEntry&&(identical(other.row, row) || other.row == row)&&(identical(other.full, full) || other.full == full));
}


@override
int get hashCode {
    return Object.hash(runtimeType,row,full);
}

@override
String toString() {
    return 'InboxEntry(row: $row, full: $full)';
}


}

/// @nodoc
abstract mixin class _$InboxEntryCopyWith<$Res> implements $InboxEntryCopyWith<$Res> {
  factory _$InboxEntryCopyWith(_InboxEntry value, $Res Function(_InboxEntry) _then) = __$InboxEntryCopyWithImpl;
@override @useResult
$Res call({
 ThreadRow row, ThreadRow full
});


@override $ThreadRowCopyWith<$Res> get row;@override $ThreadRowCopyWith<$Res> get full;

}
/// @nodoc
class __$InboxEntryCopyWithImpl<$Res>
    implements _$InboxEntryCopyWith<$Res> {
  __$InboxEntryCopyWithImpl(this._self, this._then);

  final _InboxEntry _self;
  final $Res Function(_InboxEntry) _then;

/// Create a copy of InboxEntry
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? row = null,Object? full = null,}) {
  return _then(_InboxEntry(
row: null == row ? _self.row : row // ignore: cast_nullable_to_non_nullable
as ThreadRow,full: null == full ? _self.full : full // ignore: cast_nullable_to_non_nullable
as ThreadRow,
  ));
}

/// Create a copy of InboxEntry
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$ThreadRowCopyWith<$Res> get row {
  
  return $ThreadRowCopyWith<$Res>(_self.row, (value) {
    return _then(_self.copyWith(row: value));
  });
}/// Create a copy of InboxEntry
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$ThreadRowCopyWith<$Res> get full {
  
  return $ThreadRowCopyWith<$Res>(_self.full, (value) {
    return _then(_self.copyWith(full: value));
  });
}
}

/// @nodoc
mixin _$InboxView {

/// Whether the room list is still loading, failed or is here.
 AsyncValue<void> get rooms;/// Every chat listed, by contact ID.
 IMap<String, InboxEntry> get entries;/// The rows, in order, without what [pins] shows above them.
 IList<String> get visible;/// Chats in a Matrix space or a bridged community that are still in
/// Chats: Channels lists them under their space so it can be browsed, and
/// sent over in one go (#248).
 IList<String> get waiting;/// Invites nobody has answered yet, whichever view shows. This account's
/// own requests to join wait for somebody else, so they don't count.
 int get invites;/// Pins lead Chats and Channels, by the person's ID and in their order.
 IList<String> get pinIds; IMap<String, InboxPin> get pins;
/// Create a copy of InboxView
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$InboxViewCopyWith<InboxView> get copyWith => _$InboxViewCopyWithImpl<InboxView>(this as InboxView, _$identity);



@override
bool operator ==(Object other) {
  final _this = this as InboxView;
  return identical(this, other) || (other.runtimeType == runtimeType&&other is InboxView&&(identical(other.rooms, _this.rooms) || other.rooms == _this.rooms)&&(identical(other.entries, _this.entries) || other.entries == _this.entries)&&const DeepCollectionEquality().equals(other.visible, _this.visible)&&const DeepCollectionEquality().equals(other.waiting, _this.waiting)&&(identical(other.invites, _this.invites) || other.invites == _this.invites)&&const DeepCollectionEquality().equals(other.pinIds, _this.pinIds)&&(identical(other.pins, _this.pins) || other.pins == _this.pins));
}


@override
int get hashCode {
  final _this = this as InboxView;
  return Object.hash(runtimeType,_this.rooms,_this.entries,const DeepCollectionEquality().hash(_this.visible),const DeepCollectionEquality().hash(_this.waiting),_this.invites,const DeepCollectionEquality().hash(_this.pinIds),_this.pins);
}

@override
String toString() {
  final _this = this as InboxView;
  return 'InboxView(rooms: ${_this.rooms}, entries: ${_this.entries}, visible: ${_this.visible}, waiting: ${_this.waiting}, invites: ${_this.invites}, pinIds: ${_this.pinIds}, pins: ${_this.pins})';
}


}

/// @nodoc
abstract mixin class $InboxViewCopyWith<$Res>  {
  factory $InboxViewCopyWith(InboxView value, $Res Function(InboxView) _then) = _$InboxViewCopyWithImpl;
@useResult
$Res call({
 AsyncValue<void> rooms, IMap<String, InboxEntry> entries, IList<String> visible, IList<String> waiting, int invites, IList<String> pinIds, IMap<String, InboxPin> pins
});




}
/// @nodoc
class _$InboxViewCopyWithImpl<$Res>
    implements $InboxViewCopyWith<$Res> {
  _$InboxViewCopyWithImpl(this._self, this._then);

  final InboxView _self;
  final $Res Function(InboxView) _then;

/// Create a copy of InboxView
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') @override $Res call({Object? rooms = null,Object? entries = null,Object? visible = null,Object? waiting = null,Object? invites = null,Object? pinIds = null,Object? pins = null,}) {
  return _then(InboxView(
rooms: null == rooms ? _self.rooms : rooms // ignore: cast_nullable_to_non_nullable
as AsyncValue<void>,entries: null == entries ? _self.entries : entries // ignore: cast_nullable_to_non_nullable
as IMap<String, InboxEntry>,visible: null == visible ? _self.visible : visible // ignore: cast_nullable_to_non_nullable
as IList<String>,waiting: null == waiting ? _self.waiting : waiting // ignore: cast_nullable_to_non_nullable
as IList<String>,invites: null == invites ? _self.invites : invites // ignore: cast_nullable_to_non_nullable
as int,pinIds: null == pinIds ? _self.pinIds : pinIds // ignore: cast_nullable_to_non_nullable
as IList<String>,pins: null == pins ? _self.pins : pins // ignore: cast_nullable_to_non_nullable
as IMap<String, InboxPin>,
  ));
}

}


/// Adds pattern-matching-related methods to [InboxView].
extension InboxViewPatterns on InboxView {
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

@optionalTypeArgs TResult maybeMap<TResult extends Object?>(TResult Function( _InboxView value)?  $default,{required TResult orElse(),}){
final _that = this;
switch (_that) {
case _InboxView() when $default != null:
return $default(_that);case _:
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

@optionalTypeArgs TResult map<TResult extends Object?>(TResult Function( _InboxView value)  $default,){
final _that = this;
switch (_that) {
case _InboxView():
return $default(_that);case _:
  throw StateError('Unexpected subclass');

}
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

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>(TResult? Function( _InboxView value)?  $default,){
final _that = this;
switch (_that) {
case _InboxView() when $default != null:
return $default(_that);case _:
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

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>(TResult Function( AsyncValue<void> rooms,  IMap<String, InboxEntry> entries,  IList<String> visible,  IList<String> waiting,  int invites,  IList<String> pinIds,  IMap<String, InboxPin> pins)?  $default,{required TResult orElse(),}) {final _that = this;
switch (_that) {
case _InboxView() when $default != null:
return $default(_that.rooms,_that.entries,_that.visible,_that.waiting,_that.invites,_that.pinIds,_that.pins);case _:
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

@optionalTypeArgs TResult when<TResult extends Object?>(TResult Function( AsyncValue<void> rooms,  IMap<String, InboxEntry> entries,  IList<String> visible,  IList<String> waiting,  int invites,  IList<String> pinIds,  IMap<String, InboxPin> pins)  $default,) {final _that = this;
switch (_that) {
case _InboxView():
return $default(_that.rooms,_that.entries,_that.visible,_that.waiting,_that.invites,_that.pinIds,_that.pins);case _:
  throw StateError('Unexpected subclass');

}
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

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>(TResult? Function( AsyncValue<void> rooms,  IMap<String, InboxEntry> entries,  IList<String> visible,  IList<String> waiting,  int invites,  IList<String> pinIds,  IMap<String, InboxPin> pins)?  $default,) {final _that = this;
switch (_that) {
case _InboxView() when $default != null:
return $default(_that.rooms,_that.entries,_that.visible,_that.waiting,_that.invites,_that.pinIds,_that.pins);case _:
  return null;

}
}

}

/// @nodoc


class _InboxView implements InboxView {
  const _InboxView({required this.rooms, required this.entries, required this.visible, required this.waiting, required this.invites, required this.pinIds, required this.pins});
  

/// Whether the room list is still loading, failed or is here.
@override final  AsyncValue<void> rooms;
/// Every chat listed, by contact ID.
@override final  IMap<String, InboxEntry> entries;
/// The rows, in order, without what [pins] shows above them.
@override final  IList<String> visible;
/// Chats in a Matrix space or a bridged community that are still in
/// Chats: Channels lists them under their space so it can be browsed, and
/// sent over in one go (#248).
@override final  IList<String> waiting;
/// Invites nobody has answered yet, whichever view shows. This account's
/// own requests to join wait for somebody else, so they don't count.
@override final  int invites;
/// Pins lead Chats and Channels, by the person's ID and in their order.
@override final  IList<String> pinIds;
@override final  IMap<String, InboxPin> pins;

/// Create a copy of InboxView
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
_$InboxViewCopyWith<_InboxView> get copyWith => __$InboxViewCopyWithImpl<_InboxView>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is _InboxView&&(identical(other.rooms, rooms) || other.rooms == rooms)&&(identical(other.entries, entries) || other.entries == entries)&&const DeepCollectionEquality().equals(other.visible, visible)&&const DeepCollectionEquality().equals(other.waiting, waiting)&&(identical(other.invites, invites) || other.invites == invites)&&const DeepCollectionEquality().equals(other.pinIds, pinIds)&&(identical(other.pins, pins) || other.pins == pins));
}


@override
int get hashCode {
    return Object.hash(runtimeType,rooms,entries,const DeepCollectionEquality().hash(visible),const DeepCollectionEquality().hash(waiting),invites,const DeepCollectionEquality().hash(pinIds),pins);
}

@override
String toString() {
    return 'InboxView(rooms: $rooms, entries: $entries, visible: $visible, waiting: $waiting, invites: $invites, pinIds: $pinIds, pins: $pins)';
}


}

/// @nodoc
abstract mixin class _$InboxViewCopyWith<$Res> implements $InboxViewCopyWith<$Res> {
  factory _$InboxViewCopyWith(_InboxView value, $Res Function(_InboxView) _then) = __$InboxViewCopyWithImpl;
@override @useResult
$Res call({
 AsyncValue<void> rooms, IMap<String, InboxEntry> entries, IList<String> visible, IList<String> waiting, int invites, IList<String> pinIds, IMap<String, InboxPin> pins
});




}
/// @nodoc
class __$InboxViewCopyWithImpl<$Res>
    implements _$InboxViewCopyWith<$Res> {
  __$InboxViewCopyWithImpl(this._self, this._then);

  final _InboxView _self;
  final $Res Function(_InboxView) _then;

/// Create a copy of InboxView
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? rooms = null,Object? entries = null,Object? visible = null,Object? waiting = null,Object? invites = null,Object? pinIds = null,Object? pins = null,}) {
  return _then(_InboxView(
rooms: null == rooms ? _self.rooms : rooms // ignore: cast_nullable_to_non_nullable
as AsyncValue<void>,entries: null == entries ? _self.entries : entries // ignore: cast_nullable_to_non_nullable
as IMap<String, InboxEntry>,visible: null == visible ? _self.visible : visible // ignore: cast_nullable_to_non_nullable
as IList<String>,waiting: null == waiting ? _self.waiting : waiting // ignore: cast_nullable_to_non_nullable
as IList<String>,invites: null == invites ? _self.invites : invites // ignore: cast_nullable_to_non_nullable
as int,pinIds: null == pinIds ? _self.pinIds : pinIds // ignore: cast_nullable_to_non_nullable
as IList<String>,pins: null == pins ? _self.pins : pins // ignore: cast_nullable_to_non_nullable
as IMap<String, InboxPin>,
  ));
}


}

// dart format on
