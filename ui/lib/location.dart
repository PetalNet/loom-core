import "package:geolocator/geolocator.dart";
import "package:url_launcher/url_launcher.dart";

import "style.dart";

/// A point from an RFC 5870 `geo:` URI, such as `geo:38.6,-90.2;u=35`.
typedef GeoPoint = ({double lat, double lon, double? accuracy});

GeoPoint? parseGeo(String? uri) {
  final m = RegExp(
    r"^geo:(-?\d+(?:\.\d+)?),(-?\d+(?:\.\d+)?)(?:,[^;]*)?((?:;[^;]*)*)$",
    caseSensitive: false,
  ).firstMatch(uri?.trim() ?? "");
  if (m == null) return null;
  final lat = double.parse(m[1]!);
  final lon = double.parse(m[2]!);
  if (lat.abs() > 90 || lon.abs() > 180) return null;
  final u = RegExp(r";u=(\d+(?:\.\d+)?)").firstMatch(m[3] ?? "");
  return (lat: lat, lon: lon, accuracy: u == null ? null : double.parse(u[1]!));
}

String geoUri(GeoPoint p) =>
    "geo:${p.lat.toStringAsFixed(6)},${p.lon.toStringAsFixed(6)}"
    "${p.accuracy == null ? "" : ";u=${p.accuracy!.round()}"}";

String coords(GeoPoint p) =>
    "${p.lat.toStringAsFixed(5)}, ${p.lon.toStringAsFixed(5)}";

/// The device's current position. Asks for permission on the first tap
/// (browser prompt on the web, the system dialog on Android) and throws
/// [LocationUnavailable] with a reason the user can act on.
Future<GeoPoint> currentLocation() async {
  if (!await Geolocator.isLocationServiceEnabled()) {
    throw const LocationUnavailable("Location is turned off on this device.");
  }
  var perm = await Geolocator.checkPermission();
  if (perm == LocationPermission.denied) {
    perm = await Geolocator.requestPermission();
  }
  if (perm == LocationPermission.denied ||
      perm == LocationPermission.deniedForever) {
    throw const LocationUnavailable(LocationUnavailable.blocked);
  }
  final p = await Geolocator.getCurrentPosition(
    locationSettings: const LocationSettings(
      timeLimit: Duration(seconds: 20),
    ),
  );
  return (lat: p.latitude, lon: p.longitude, accuracy: p.accuracy);
}

class LocationUnavailable implements Exception {
  const new(this.reason);

  /// Permission was refused; on Android the composer line opens the app's
  /// settings.
  static const blocked = "Location blocked. Allow it in settings.";
  final String reason;
  @override
  String toString() => reason;
}

/// A shared location in a bubble: pin, coordinates and accuracy; tapping
/// opens it in OpenStreetMap. Loom draws no map tiles yet.
class LocationCard extends StatelessWidget {
  const new(this.point, {required this.ink, super.key});
  final GeoPoint point;
  final Color ink;

  Uri get _map => Uri.https("www.openstreetmap.org", "/", {
    "mlat": "${point.lat}",
    "mlon": "${point.lon}",
  }).replace(fragment: "map=16/${point.lat}/${point.lon}");

  @override
  Widget build(BuildContext c) => Tooltip(
    message: "Open in OpenStreetMap",
    child: InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => launchUrl(_map, mode: LaunchMode.externalApplication),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 10,
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: ink.withValues(alpha: .12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(Symbols.location_on_rounded, color: ink, size: 22),
            ),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text("Location", style: type(15, FontWeight.w600, ink)),
                  Text(
                    [
                      coords(point),
                      if (point.accuracy case final a?) "±${a.round()} m",
                    ].join(" · "),
                    style: type(13, FontWeight.w400, ink.withValues(alpha: .8)),
                  ),
                ],
              ),
            ),
            Icon(Symbols.open_in_new_rounded, size: 16, color: ink),
          ],
        ),
      ),
    ),
  );

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<GeoPoint>("point", point))
      ..add(ColorProperty("ink", ink));
  }
}
