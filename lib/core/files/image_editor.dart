import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Тип простого преобразования изображения, выполняемого в отдельном изоляте.
enum ImageTransformKind { rotateLeft, rotateRight, flipHorizontal }

/// Входные данные для [transformImageBytes].
class ImageTransformRequest {
  const ImageTransformRequest({
    required this.bytes,
    required this.fileName,
    required this.kind,
  });

  final Uint8List bytes;
  final String fileName;
  final ImageTransformKind kind;
}

/// Поворачивает или отражает изображение. Возвращает `null`, если формат
/// не удалось декодировать. Предназначена для вызова через `compute`.
Uint8List? transformImageBytes(ImageTransformRequest request) {
  final img.Image? decoded;
  try {
    decoded = img.decodeImage(request.bytes);
  } catch (_) {
    return null;
  }
  if (decoded == null) return null;

  // Применяем EXIF-ориентацию, чтобы поворот всегда совпадал с тем, что видит
  // пользователь на экране.
  final oriented = img.bakeOrientation(decoded);

  final transformed = switch (request.kind) {
    ImageTransformKind.rotateLeft => img.copyRotate(oriented, angle: -90),
    ImageTransformKind.rotateRight => img.copyRotate(oriented, angle: 90),
    ImageTransformKind.flipHorizontal => img.flipHorizontal(oriented),
  };

  final lower = request.fileName.toLowerCase();
  if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) {
    return Uint8List.fromList(img.encodeJpg(transformed, quality: 92));
  }
  return Uint8List.fromList(img.encodePng(transformed));
}
