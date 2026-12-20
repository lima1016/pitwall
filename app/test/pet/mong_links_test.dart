import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/pet/crew_painter.dart';
import 'package:pitwall_app/pet/mong_motion.dart';
import 'package:pitwall_app/pet/mong_sheet.dart';
import 'package:pitwall_app/pet/pet_figure.dart';
import 'package:pitwall_app/pet/pet_mood.dart';
import 'package:pitwall_app/pet/pet_settings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('앞발은 종을 치는 몽이와 같은 원화에서 가져온다', () {
    expect(MongMotion.tap.row, MongMotion.bell.row);
  });

  test('쉬거나 일하거나 기다리는 동안 네 동작을 빠짐없이 연결한다', () {
    final random = MongMotions(Random(53));
    for (final mood in [PetMood.idle, PetMood.working, PetMood.waiting]) {
      final seen = <MongMotion>{};
      var motion = random.next(mood);
      for (var i = 0; i < 16; i++) {
        seen.add(motion);
        final next = random.next(mood, continuing: true);
        expect(MongLink.after(motion).to, next);
        motion = next;
      }
      expect(seen, unorderedEquals(MongMotion.of(mood)));
    }
    expect(MongLink.after(MongMotion.bell).to, MongMotion.tap);
    expect(MongLink.after(MongMotion.roll).to, MongMotion.nap);
    expect(MongLink.after(MongMotion.typing).to, MongMotion.delivery);
  });

  test('연결 장면은 앞뒤 동작이 같이 쓰고 같은 프레임을 두 번 그리지 않는다', () {
    for (final link in MongLink.values) {
      final before = MongSheet.timeline(link.from, continuing: false);
      final after = MongSheet.timeline(link.to, continuing: true);
      expect(before.first.sheet.link, isNull);
      expect(before.last.sheet.link, link);
      expect(after.first.sheet.link, link);
      final a = before.last, b = after.first;
      expect(a.sheet.index(MongMotion.cycle - a.origin - .00001) + 1, b.sheet.index(-b.origin));
      for (final steps in [before, after]) {
        for (var i = 0; i < 276; i++) {
          final t = i / 60;
          final step = steps.firstWhere((s) => t < s.end);
          final sheet = step.sheet;
          expect(sheet.index(t - step.origin), inInclusiveRange(0, sheet.frames - 1), reason: '${sheet.link} $t');
        }
      }
    }
    for (final motion in MongMotion.of(PetMood.done)) {
      final steps = MongSheet.timeline(motion, continuing: false);
      expect(steps.single.sheet.link, isNull);
      expect(steps.single.sheet.index(10), steps.single.sheet.frames - 1);
    }
  });

  testWidgets('종을 치던 연결 장면을 앞발 동작에서 이어 그린다', (tester) async {
    final clock = ValueNotifier(4.58);
    addTearDown(clock.dispose);
    Future<void> show(MongMotion motion, double start) => tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(),
        child: Center(
          child: crewPicture(
            BuiltinPet.mong,
            PetMood.waiting,
            64,
            start: start,
            continuing: start > 0,
            clock: clock,
            mongMotion: motion,
          ),
        ),
      ),
    );
    final painted = find.byWidgetPredicate((w) => w is CustomPaint && w.painter is CrewPainter && (w.painter! as CrewPainter).playback != null);
    CrewPainter current() => tester.widget<CustomPaint>(painted).painter! as CrewPainter;
    await show(MongMotion.bell, 0);
    for (var i = 0; i < 200 && painted.evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    expect(current().frame().$1.link, MongLink.bell);
    clock.value = 4.61;
    await show(MongMotion.tap, MongMotion.cycle);
    final (sheet, index) = current().frame();
    expect(sheet.link, MongLink.bell);
    expect(index, MongLink.bell.before);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
