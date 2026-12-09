import "package:flutter/foundation.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:material_symbols_icons/symbols.dart";
import "package:material_ui/material_ui.dart";

import "../../providers.dart";
import "../app/theme.dart";
import "../features/session/domain/session.dart";
import "network_mark.dart";
import "photo.dart";

class Avatar extends ConsumerWidget {
  const new(
    this.p, {
    this.size = 48,
    this.badges = true,
    this.active,
    this.photoSource,
    super.key,
  });
  final Contact p;
  final double size;
  final bool badges;
  final String? active;

  /// A media source to show when the room itself has no avatar, such as a
  /// DM partner's avatar taken from their messages.
  final String? photoSource;
  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final photo = const {
      "ines": "chelsea",
      "milo": "deep-field",
      "theo": "meadow",
      "june": "camera",
      "studio": "rocket",
      "sage": "coffee",
      "iris": "rocket",
      "darkroom": "camera",
      "weekenders": "meadow",
      "printroom": "coffee",
      "gear": "chelsea",
      "screenings": "deep-field",
    }[p.id];
    final routes =
        [
              ...p.routes.where((r) => r.roomId != active).toList().reversed,
              ...p.routes.where((r) => r.roomId == active),
            ]
            .where(
              (r) => ref
                  .watch(networkOptionsProvider(r.network))
                  .contains(NetworkOption.icon),
            )
            .toList();
    // One badge per network (merged contacts often have several rooms on
    // the same network), the active one in front. Past three, show two
    // marks and a +N pill so the fan stays inside the avatar.
    final nets = <Network>[];
    for (final r in routes.reversed) {
      if (!nets.contains(r.network)) nets.add(r.network);
    }
    final extra = nets.length > 3 ? nets.length - 2 : 0;
    final shown = (extra > 0 ? nets.take(2) : nets).toList().reversed.toList();
    final slots = shown.length + (extra > 0 ? 1 : 0);
    // Mock geometry: a 16 dp badge on 40 dp avatars, 20 dp on 64 dp pins,
    // cut out of the avatar by a 2 dp surface ring. The ring sits inside
    // the avatar's square bounds so nothing pokes past its lower-right
    // edge (review 12-03); more networks fan out to the left.
    // Small avatars take a 14 dp mark and a 1.5 dp ring, inside the
    // avatar's bounds, so the ring's rounded corner clears a centred
    // initial (review 12-03); desktop9's 16 dp mark only fits by
    // overhanging the circle, which round 3 ruled out.
    // A live room's own avatar, or its DM partner's.
    final session = ref.watch(accountProvider).value;
    final rooms = session == null || photo != null
        ? null
        : ref.watch(roomListProvider(session)).value;
    final ids = {for (final r in p.routes) r.roomId};
    final source =
        rooms
            ?.where((r) => ids.contains(r.id) && r.avatar != null)
            .firstOrNull
            ?.avatar ??
        photoSource;
    // A group without a photo shows two of its people, the most recently
    // active in front (Eli 12-05; Beeper's stacked faces).
    final faces = source != null || photo != null
        ? const <Typer>[]
        : rooms
                  ?.where((r) => ids.contains(r.id) && r.faces.length >= 2)
                  .firstOrNull
                  ?.faces ??
              const <Typer>[];
    final mark = size >= 56 ? 20.0 : 14.0;
    final ring = size >= 56 ? 2.0 : 1.5;
    final step = mark * .75;
    final bg = Theme.of(c).scaffoldBackgroundColor;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          if (faces.length >= 2 && session != null)
            _FaceStack(session: session, faces: faces, size: size)
          else
            ClipOval(
              child: Container(
                width: size,
                height: size,
                // A visible tonal circle on both the sidebar and the pane
                // (review 12-03), so the badge sits on something.
                color: Theme.of(c).colorScheme.surfaceContainerHighest,
                alignment: Alignment.center,
                child: photo == null && source != null && session != null
                    ? MatrixPhoto(
                        session: session,
                        source: source,
                        size: size,
                        fallback: _initial(p, size),
                      )
                    : photo != null
                    ? Image.asset(
                        "assets/avatars/$photo.jpg",
                        width: size,
                        height: size,
                        fit: BoxFit.cover,
                      )
                    : _initial(p, size),
              ),
            ),
          if (badges && nets.isNotEmpty)
            Positioned(
              bottom: 0,
              right: 0,
              child: SizedBox(
                width: mark + 2 * ring + (slots - 1) * step,
                height: mark + 2 * ring,
                child: Stack(
                  children: [
                    for (final (i, n) in shown.indexed)
                      Positioned(
                        right: (shown.length - 1 - i) * step,
                        top: 0,
                        child: Container(
                          padding: EdgeInsets.all(ring),
                          decoration: BoxDecoration(
                            color: bg,
                            borderRadius: BorderRadius.circular(
                              mark * .35 + ring,
                            ),
                          ),
                          child: Mark(n, size: mark, element: p.id == "theo"),
                        ),
                      ),
                    // The +N pill draws last, on top of the fan, so a mark
                    // never covers its count (review 12-03).
                    if (extra > 0)
                      Positioned(
                        left: 0,
                        top: 0,
                        child: Container(
                          padding: EdgeInsets.all(ring),
                          decoration: BoxDecoration(
                            color: bg,
                            borderRadius: BorderRadius.circular(
                              mark * .35 + ring,
                            ),
                          ),
                          child: Container(
                            width: mark,
                            height: mark,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: Theme.of(c)
                                  .colorScheme
                                  .surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(mark * .35),
                            ),
                            child: Text(
                              "+$extra",
                              style: type(
                                mark * .55,
                                FontWeight.w700,
                                Theme.of(c).colorScheme.onSurface,
                              ).copyWith(height: 1),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<Contact>("p", p))
      ..add(DoubleProperty("size", size))
      ..add(DiagnosticsProperty<bool>("badges", badges))
      ..add(StringProperty("photoSource", photoSource))
      ..add(StringProperty("active", active));
  }
}

/// Two people as one avatar: the older face up and to the right, the most
/// recent one down and to the left in front, cut out of it by a ring. The
/// diagonal runs this way so the network badge in the lower right corner
/// never covers a face's initial.
class _FaceStack extends StatelessWidget {
  const new({required this.session, required this.faces, required this.size});
  final LoomSession session;
  final List<Typer> faces;
  final double size;

  @override
  Widget build(BuildContext c) {
    final face = size * .64;
    final ring = size >= 56 ? 2.0 : 1.5;
    final s = Theme.of(c).colorScheme;
    Widget one(Typer t) => ClipOval(
      child: Container(
        width: face,
        height: face,
        color: s.surfaceContainerHighest,
        alignment: Alignment.center,
        child: MatrixPhoto(
          session: session,
          source: t.avatar,
          size: face,
          fallback: Text(
            t.name.trim().isEmpty
                ? "?"
                : t.name.trim().characters.first.toUpperCase(),
            style: type(face * .42, FontWeight.w500).copyWith(height: 1),
          ),
        ),
      ),
    );
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        children: [
          Positioned(right: 0, top: 0, child: one(faces[1])),
          Positioned(
            left: 0,
            bottom: 0,
            child: Container(
              padding: EdgeInsets.all(ring),
              decoration: BoxDecoration(
                color: Theme.of(c).scaffoldBackgroundColor,
                shape: BoxShape.circle,
              ),
              child: one(faces[0]),
            ),
          ),
        ],
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<LoomSession>("session", session))
      ..add(IterableProperty<Typer>("faces", faces))
      ..add(DoubleProperty("size", size));
  }
}

/// The avatar's initial (or an icon) when there is no photo.
///
/// Number-only contacts get a person, not "+" (review
/// 12-03); small avatars take one letter so it stays
/// clear of the badge.
Widget _initial(Contact p, double size) =>
    p.kind == Kind.chats && !RegExp(r"^[+\d\s().-]*$").hasMatch(p.name)
    ? Text(
        p.name
            .trim()
            .split(RegExp(r"\s+"))
            .where((s) => s.isNotEmpty)
            .take(size >= 56 ? 2 : 1)
            .map((s) => s.characters.first.toUpperCase())
            .join(),
        textAlign: TextAlign.center,
        style: type(size * (size >= 56 ? .4 : .36), FontWeight.w500).copyWith(
          height: 1,
          leadingDistribution: TextLeadingDistribution.even,
        ),
      )
    : Icon(
        p.kind == Kind.chats
            ? Symbols.person_rounded
            : p.kind == Kind.channels
            ? Symbols.radio_rounded
            : switch (p.id) {
                "weather" => Symbols.wb_sunny_rounded,
                "calendar" => Symbols.calendar_month_rounded,
                "relay" => Symbols.hub_rounded,
                "marquee" => Symbols.movie_rounded,
                "courier" => Symbols.local_shipping_rounded,
                "dispatch" => Symbols.newspaper_rounded,
                _ => Symbols.smart_toy_rounded,
              },
        size: size * (size >= 56 ? .48 : .44),
      );
