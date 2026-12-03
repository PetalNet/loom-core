import "dart:ui";

import "package:image_picker/image_picker.dart";

void Function() listenForAttachments({
  required bool Function(Offset? point) accepts,
  required void Function(List<XFile> files) onFiles,
}) => () {};
