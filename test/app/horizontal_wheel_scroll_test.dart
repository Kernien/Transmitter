import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transmitter/app/widgets/horizontal_wheel_scroll.dart';

void main() {
  testWidgets('HorizontalWheelScroll прокручивает горизонтальный список вертикальным колёсиком мыши', (
    tester,
  ) async {
    ScrollController? captured;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 300,
            height: 44,
            child: HorizontalWheelScroll(
              builder: (_, controller) {
                captured = controller;
                return ListView(
                  controller: controller,
                  scrollDirection: Axis.horizontal,
                  children: [
                    for (var i = 0; i < 20; i++)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: Chip(label: Text('#тег$i')),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );

    expect(captured, isNotNull);
    expect(captured!.offset, 0);
    expect(captured!.position.maxScrollExtent, greaterThan(0));

    final center = tester.getCenter(find.byType(HorizontalWheelScroll));
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(center));
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, 120)));
    await tester.pump();

    expect(captured!.offset, 120);

    // Прокрутка вверх возвращает назад к началу
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, -120)));
    await tester.pump();

    expect(captured!.offset, 0);
  });
}
