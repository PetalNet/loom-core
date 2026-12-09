// Ported from Parker's Loom motion lab (NAS: /mnt/nas/Tooling/janet-202/loom/mac-Developer-Loom/Loom/examples/motion_lab/lib/network_palette.dart),
// with his approval, for the splash's formation.
// Parker's code is kept as written; these lints would restyle it.
// ignore_for_file: prefer_int_literals

import "package:flutter/widgets.dart";

// Exact accents + NET_DOTS from Loom/.impeccable/reference/networks.ts.
// All 27 network identities; duplicate colors shared, not invented replacements.
// Cyclic OKLab-neighbor order and distance spacing minimize abrupt color detours.
const loomThreadPalette = <Color>[
  Color(0xFFE1457F), // instagram
  Color(0xFFE1306C), // instagram gradient
  Color(0xFFE01E5A), // slack gradient
  Color(0xFFED1965), // gitter
  Color(0xFFFF5280), // messenger gradient
  Color(0xFFF5455C), // rocketchat
  Color(0xFFEA4335), // googlechat gradient
  Color(0xFFF77737), // instagram gradient
  Color(0xFFFCAF45), // instagram gradient
  Color(0xFFECB22E), // slack gradient
  Color(0xFFFBBC04), // googlechat gradient
  Color(0xFFFEE500), // kakaotalk
  Color(0xFF25D366), // whatsapp
  Color(0xFF06C755), // line
  Color(0xFF07C160), // wechat
  Color(0xFF34A853), // googlechat, googlevoice, googlechat gradient
  Color(0xFF43A047), // xmpp
  Color(0xFF2EB67D), // slack gradient
  Color(0xFF0DBD8B), // matrix
  Color(0xFF9AA0A6), // x
  Color(0xFF86A9FF), // googlemessages gradient
  Color(0xFF66C0F4), // steam
  Color(0xFF36C5F0), // slack gradient
  Color(0xFF00AFF0), // groupme
  Color(0xFF2AABEE), // telegram
  Color(0xFF0099FF), // messenger gradient
  Color(0xFF5B9BF8), // sms
  Color(0xFF6F8CF9), // signal
  Color(0xFF7983F5), // discord
  Color(0xFF578CFF), // googlemessages gradient
  Color(0xFF4A8AE0), // mattermost
  Color(0xFF3B8AE0), // linkedin
  Color(0xFF4285F4), // googlechat gradient
  Color(0xFF4D84F7), // imessage
  Color(0xFF1185FE), // bluesky
  Color(0xFF1A73E8), // googlemessages
  Color(0xFF2D6CF6), // loom
  Color(0xFF0057CC), // googlemessages gradient
  Color(0xFF405DE6), // instagram gradient
  Color(0xFF6953F2), // beeper
  Color(0xFFA033FF), // messenger, messenger gradient
  Color(0xFF833AB4), // instagram gradient
  Color(0xFFB06AB3), // slack
];

const loomPaletteStops = <double>[
  0.00000000,
  0.01200207,
  0.02146819,
  0.03207155,
  0.06143894,
  0.07990619,
  0.09723257,
  0.13499051,
  0.18163495,
  0.19376164,
  0.20789025,
  0.24514746,
  0.32645015,
  0.33996404,
  0.34857188,
  0.37394423,
  0.38224675,
  0.40988762,
  0.41804453,
  0.47118878,
  0.51778479,
  0.54401353,
  0.55588189,
  0.58001158,
  0.58447691,
  0.60711639,
  0.62366986,
  0.63884477,
  0.64756936,
  0.66308213,
  0.68096620,
  0.68525838,
  0.69820914,
  0.70212766,
  0.71459184,
  0.73430400,
  0.74486129,
  0.77708538,
  0.79980978,
  0.82088635,
  0.85851572,
  0.90379443,
  0.95608328,
  1.0,
];
