import 'package:flutter/widgets.dart';

import '../core/persistence/key_value_store.dart';

/// Управление масштабом всего интерфейса (текст, значки, кнопки, панели).
/// Хранится только на этом устройстве, как тема и язык.
class UiScaleController extends ChangeNotifier {
  UiScaleController(this._store);

  static const String _storeKey = 'ui_scale';

  /// Минимальный масштаб (80%).
  static const double minScale = 0.8;

  /// Максимальный масштаб (140%).
  static const double maxScale = 1.4;

  /// Масштаб по умолчанию (100%).
  static const double defaultScale = 1.0;

  /// Шаг изменения масштаба (5%).
  static const double step = 0.05;

  /// Количество делений слайдера между [minScale] и [maxScale].
  static const int divisions = 12;

  /// Быстрые пресеты масштаба в диалоге настроек.
  static const List<double> presets = [0.85, 1.0, 1.15, 1.3];

  final SecureKeyValueStore _store;

  double _scale = defaultScale;

  /// Текущий коэффициент масштабирования (`0.8`..`1.4`).
  double get scale => _scale;

  /// Текущий масштаб в процентах (`80`..`140`).
  int get percent => (_scale * 100).round();

  /// Используется ли масштаб по умолчанию (100%).
  bool get isDefault => percent == 100;

  /// Нормализует произвольное значение к ближайшему шагу в допустимых границах.
  static double normalize(double value) {
    if (value.isNaN || value.isInfinite) return defaultScale;
    final clamped = value.clamp(minScale, maxScale);
    final steps = ((clamped - minScale) / step).round();
    final snapped = minScale + steps * step;
    return double.parse(snapped.clamp(minScale, maxScale).toStringAsFixed(2));
  }

  Future<void> load() async {
    final stored = await _store.read(_storeKey);
    if (stored != null && stored.isNotEmpty) {
      final parsed = double.tryParse(stored.trim());
      if (parsed != null) {
        _scale = normalize(parsed);
      }
    }
    notifyListeners();
  }

  Future<void> setScale(double value) async {
    final next = normalize(value);
    if ((next - _scale).abs() < 0.001) return;
    _scale = next;
    await _store.write(_storeKey, _scale.toStringAsFixed(2));
    notifyListeners();
  }

  Future<void> increase() => setScale(_scale + step);

  Future<void> decrease() => setScale(_scale - step);

  Future<void> reset() => setScale(defaultScale);
}

/// Применяет пропорциональное масштабирование ко всему дереву интерфейса
/// с пересчётом [MediaQuery], чтобы элементы, диалоги, поля и клики оставались
/// точными и не обрезались по краям окна.
class UiScaleWrapper extends StatelessWidget {
  const UiScaleWrapper({super.key, required this.scale, required this.child});

  final double scale;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if ((scale - 1.0).abs() < 0.001) return child;
    final mq = MediaQuery.of(context);
    return MediaQuery(
      data: mq.copyWith(
        size: mq.size / scale,
        padding: mq.padding / scale,
        viewPadding: mq.viewPadding / scale,
        viewInsets: mq.viewInsets / scale,
        systemGestureInsets: mq.systemGestureInsets / scale,
        devicePixelRatio: mq.devicePixelRatio * scale,
      ),
      child: FractionallySizedBox(
        widthFactor: 1 / scale,
        heightFactor: 1 / scale,
        child: Transform.scale(scale: scale, child: child),
      ),
    );
  }
}
