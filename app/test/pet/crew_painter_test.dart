import 'dart:math' show Random;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/main.dart' show themeFor;
import 'package:pitwall_app/pet/crew_painter.dart';
import 'package:pitwall_app/pet/mong_motion.dart';
import 'package:pitwall_app/pet/pet_figure.dart';
import 'package:pitwall_app/pet/pet_settings.dart';
import 'package:pitwall_app/pet/pet_mood.dart';
import 'package:pitwall_app/theme/tokens.dart';

import 'mong_poses.dart';

typedef _SampleMotion = Future<List<int>> Function(double);

const _frame = ValueKey('crew-frame');
Future<void> showPet(WidgetTester tester, BuiltinPet pet, PetMood mood, {bool reduce = false}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: themeFor(Palette.dark),
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduce),
        child: Center(
          child: RepaintBoundary(
            key: _frame,
            child: PetFigure(mood: mood, art: null, crew: pet, size: 136),
          ),
        ),
      ),
    ),
  );
  final context = tester.element(find.byKey(_frame));
  await tester.runAsync(() => precacheImage(AssetImage('assets/pets/${pet.name}-${mood.name}.png'), context));
  if (pet == BuiltinPet.mong && !reduce) {
    await tester.runAsync(() => precacheImage(AssetImage('assets/pets/mong-actions-${mood.name}.png'), context));
  }
  await tester.pump();
}

CrewPainter painter(WidgetTester tester) =>
    tester.widget<CustomPaint>(find.byWidgetPredicate((w) => w is CustomPaint && w.painter is CrewPainter)).painter
        as CrewPainter;

Future<List<int>> pixels(WidgetTester tester) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
  return (await tester.runAsync(() async {
    final image = await boundary.toImage();
    try {
      return (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  testWidgets('산타 옷은 정지 자세와 공놀이, 연결 장면까지 이어지며 벗기면 원본과 같다', (tester) async {
    final clock = ValueNotifier(0.0);
    addTearDown(clock.dispose);
    Future<List<int>> draw(bool christmas, {bool still = false}) async {
      await tester.pumpWidget(Center(
        child: RepaintBoundary(
          key: _frame,
          child: crewPicture(
            BuiltinPet.mong, PetMood.idle, 136,
            clock: still ? null : clock, mongMotion: MongMotion.ball, christmas: christmas,
          ),
        ),
      ));
      final context = tester.element(find.byKey(_frame));
      final names = christmas ? ['santa', 'santa-idle', 'santa-waiting', 'christmas'] : ['idle', 'actions-idle', 'actions-waiting'];
      for (final name in names) {
        await tester.runAsync(() => precacheImage(AssetImage('assets/pets/mong-$name.png'), context));
      }
      await tester.pump();
      return pixels(tester);
    }

    for (final t in [0.0, .9, 4.55]) {
      clock.value = t;
      final original = await draw(false, still: t == 0);
      final dressed = await draw(true, still: t == 0);
      expect(dressed[(125 * 136 + 68) * 4 + 3], greaterThan(180), reason: '발밑 눈밭');
      expect(original[(125 * 136 + 68) * 4 + 3], 0);
      expect(painter(tester).christmas, isNotNull);
      if (t == 0) expect(painter(tester).image.height, 1536);
      if (t != 0) expect(painter(tester).playback!.originals.keys, everyElement(contains('mong-santa')));
      if (t == 4.55) expect(painter(tester).frame().$1.link, MongLink.ball);
      if (t == 0) expect(painter(tester).clock, isNull);
      expect(await draw(false, still: t == 0), equals(original));
    }
  });

  testWidgets('솜이의 동작 줄이기는 점프를 건너뛰고 꽃을 안은 마지막 장면을 보여 준다', (tester) async {
    await showPet(tester, BuiltinPet.somi, PetMood.done);
    await tester.pump(const Duration(seconds: 2));
    final end = await pixels(tester);
    await showPet(tester, BuiltinPet.somi, PetMood.done, reduce: true);
    expect(painter(tester).clock, isNull);
    expect(await pixels(tester), equals(end));
    expect(debugPetClocksRunning, 0);
  });

  Future<_SampleMotion> showMotion(WidgetTester tester, PetMood mood, MongMotion motion) async {
    final clock = ValueNotifier(0.0);
    addTearDown(clock.dispose);
    await tester.pumpWidget(
      Center(
        child: RepaintBoundary(
          key: _frame,
          child: crewPicture(BuiltinPet.mong, mood, 136, clock: clock, mongMotion: motion),
        ),
      ),
    );
    final context = tester.element(find.byKey(_frame));
    await tester.runAsync(() => precacheImage(AssetImage('assets/pets/mong-actions-${mood.name}.png'), context));
    return (double t) async {
      clock.value = t;
      await tester.pump();
      return pixels(tester);
    };
  }

  testWidgets('몽이는 두 번 고개를 들며 짖고 토끼 인형을 물고 흔든다', (tester) async {
    final bark = await showMotion(tester, PetMood.waiting, MongMotion.bark);
    Future<int> top(double t) async {
      final rgba = await bark(t);
      for (var y = 0; y < 136; y++) {
        for (var x = 40; x < 90; x++) {
          if (rgba[(y * 136 + x) * 4 + 3] > 180) return y;
        }
      }
      throw StateError('몽이 머리가 보이지 않는다');
    }

    expect(await top(.63), lessThan(await top(.37) - 5));
    expect(await top(1.13), lessThan(await top(.86) - 5));
    final plush = await showMotion(tester, PetMood.idle, MongMotion.plush);
    Future<Offset> bunny(double t) async {
      final rgba = await plush(t);
      var sum = Offset.zero;
      var count = 0;
      for (var y = 38; y < 123; y++) {
        for (var x = 72; x < 136; x++) {
          final i = (y * 136 + x) * 4;
          if (rgba[i + 1] > rgba[i] + 5 && rgba[i + 3] > 180) {
            sum += Offset(x.toDouble(), y.toDouble());
            count++;
          }
        }
      }
      expect(count, greaterThan(50));
      return sum / count.toDouble();
    }

    expect((await bunny(1.69)).dy, lessThan((await bunny(.3)).dy - 4));
    // 전환 양쪽에서 속도가 달라지므로 한 번 왕복하는 동안 실제로 움직인 폭을 잰다.
    final swing = [for (var frame = 72; frame <= 132; frame += 4) (await bunny(frame / 60)).dx];
    final left = swing.reduce((a, b) => a < b ? a : b);
    expect(swing.take(4).any((x) => x > left + 7), isTrue, reason: '왼쪽으로 흔들기 $swing');
    expect(swing.skip(12).any((x) => x > left + 7), isTrue, reason: '오른쪽으로 돌아오기 $swing');
    expect((await bunny(4.36)).dy, greaterThan((await bunny(1.69)).dy + 4));
  });

  // 기존 동작의 주요 시점과 원화를 교체하는 프레임 양쪽을 위젯에서 확인한다.
  for (final (mood, motion, times) in [
    (PetMood.waiting, MongMotion.bark, [.3, .52, .78, 1.0, 1.35]),
    (PetMood.idle, MongMotion.plush, [.45, .92, 1.25, 1.55, 3.55, 4.0]),
    (PetMood.working, MongMotion.typing, [.17, .33, .53, 1.46, 2.0]),
    (PetMood.waiting, MongMotion.bell, [.38, .78, 1.02, 1.33, 1.58]),
    (PetMood.working, MongMotion.read, [.63, 1.13, 1.54, 2.08]),
    (PetMood.done, MongMotion.horn, [.18, .36, .78]),
  ]) {
    testWidgets('몽이 ${motion.name} 동작에서 자세 전환 전후에 몸 전체가 튀지 않는다', (tester) async {
      final sample = await showMotion(tester, mood, motion);

      Future<double> change(double from, double to) async {
        final before = await sample(from);
        final after = await sample(to);
        var delta = 0;
        for (var i = 0; i < before.length; i++) {
          delta += (before[i] - after[i]).abs();
        }
        return delta / (255 * before.length);
      }

      final cuts = mongPoseChanges[motion]!;
      final frames = {
        for (final t in times) (t * 60).round(),
        for (final frame in cuts.keys) ...[frame - 1, frame, frame + 1],
      };
      for (final frame in frames) {
        final delta = await change((frame - .5) / 60, (frame + .5) / 60);
        expect(delta, lessThan(cuts.containsKey(frame) ? .14 : .065), reason: '$frame번째 장');
      }
      if (motion == MongMotion.horn) {
        // 피리를 물고 있는 동안 실제로 펴졌다가 다시 말려야 한다.
        Future<(int, double)> horn(double t) async {
          final rgba = await sample(t);
          // 몽이가 고개를 기울이면 코와 피리 끝이 같이 이동하므로 코를 기준으로 길이를 잰다.
          var nose = 0, count = 0;
          for (var y = 48; y < 66; y++) {
            for (var x = 71; x < 96; x++) {
              final p = (136 * y + x) * 4;
              if (rgba[p + 3] > 200 && rgba[p] < 130 && rgba[p + 1] < 90 && rgba[p + 2] < 80) {
                nose += x;
                count++;
              }
            }
          }
          expect(count, greaterThan(8));
          for (var x = 135; x > 0; x--) {
            // 날리는 꽃가루 한 조각은 피리 끝보다 가늘다.
            var thickness = 0;
            for (var y = 48; y < 70; y++) {
              if (rgba[(136 * y + x) * 4 + 3] > 150) thickness++;
              if (thickness >= 5) return (x, x - nose / count);
            }
          }
          throw StateError('피리 끝이 보이지 않는다');
        }

        final (tip, extended) = await horn(.54);
        expect(tip, greaterThan(113));
        expect((await horn(.37)).$2, lessThan(extended - 10));
        expect((await horn(.77)).$2, lessThan(extended - 10));
      }
      if (motion == MongMotion.read) {
        expect(await change(1.21, 1.48), greaterThan(.01), reason: '앞발로 종이를 넘기는 중에도 움직인다');
      }
    });
  }

  testWidgets('몽이가 공을 쫓아 뛰는 동안 공은 먼저 튀었다가 앞발 쪽으로 내려온다', (tester) async {
    final sample = await showMotion(tester, PetMood.idle, MongMotion.ball);
    Future<Offset> ball(double t) async {
      final rgba = await sample(t);
      var sum = Offset.zero;
      var count = 0;
      for (var y = 70; y < 125; y++) {
        for (var x = 74; x < 136; x++) {
          final i = (136 * y + x) * 4;
          if (rgba[i] > 170 && rgba[i] - rgba[i + 1] > 93 && rgba[i + 3] > 200) {
            sum += Offset(x.toDouble(), y.toDouble());
            count++;
          }
        }
      }
      expect(count, greaterThan(35));
      return sum / count.toDouble();
    }

    final up = await ball(.88);
    final down = await ball(1.19);
    expect(down.dx, lessThan(up.dx - 6));
    expect(down.dy, greaterThan(up.dy + 8));
    // 품에서 공을 내려놓자마자 한 번에 앞발 끝까지 건너뛰지 않는다.
    final held = await ball(113 / 60);
    final released = await ball(114 / 60);
    final rolling = await ball(120 / 60);
    final resting = await ball(126 / 60);
    expect((released - held).distance, lessThan(4));
    expect(rolling.dx, inExclusiveRange(released.dx + 3, resting.dx - 3));
    expect((rolling.dy - resting.dy).abs(), lessThan(3));
  });

  testWidgets('완료 원반은 오른쪽 위에서 몽이에게 날아온다', (tester) async {
    final sample = await showMotion(tester, PetMood.done, MongMotion.frisbee);
    Future<int> rightEdge(double t) async {
      final rgba = await sample(t);
      for (var x = 135; x >= 0; x--) {
        for (var y = 0; y < 48; y++) {
          if (rgba[(136 * y + x) * 4 + 3] > 170) return x;
        }
      }
      return -1;
    }

    final start = await rightEdge(0);
    final approaching = await rightEdge(.24);
    final caught = await rightEdge(.5);
    expect(start, inInclusiveRange(125, 134));
    expect(approaching, lessThan(start - 6));
    expect(caught, inInclusiveRange(90, approaching - 1));
  });

  test('몽이는 상태마다 독립적으로 동작을 섞고 마지막에 나온 동작은 바로 반복하지 않는다', () {
    final motions = MongMotions(Random(42));
    final all = <MongMotion>{};
    for (final mood in PetMood.values) {
      final orders = <String>{};
      MongMotion? last;
      for (var round = 0; round < 10; round++) {
        final group = List.generate(4, (_) => motions.next(mood));
        expect(group.first, isNot(last));
        expect(group, unorderedEquals(MongMotion.of(mood)));
        last = group.last;
        orders.add(group.join(','));
        all.addAll(group);
      }
      expect(orders.length, greaterThan(1));
    }
    expect(all, hasLength(16));
  });

  testWidgets('몽이는 화면을 다시 그리거나 창이 비활성화돼도 동작을 바꾸지 않는다', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    for (final mood in [PetMood.idle, PetMood.working, PetMood.waiting]) {
      await showPet(tester, BuiltinPet.mong, mood);
      await tester.pump(const Duration(seconds: 3));
      final move = painter(tester).mongMotion;
      expect(move, isNotNull);
      await showPet(tester, BuiltinPet.mong, mood);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump(const Duration(seconds: 6));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(painter(tester).mongMotion, move);
      await tester.pump(const Duration(seconds: 1));
      expect(painter(tester).mongMotion, isNot(move));
    }
  });

  for (final mood in PetMood.values) {
    testWidgets('몽이 ${mood.name} 동작 네 가지가 한 번씩 나오고 다음 묶음과도 겹치지 않는다', (tester) async {
      final frames = <int>[];
      for (var i = 0; i < 5; i++) {
        // 대기는 한 상태로 이어 보고, 나머지는 다시 진입해 같은 시점의 그림을 비교한다.
        if (mood != PetMood.waiting) {
          await showPet(tester, BuiltinPet.mong, mood == PetMood.working ? PetMood.idle : PetMood.working);
        }
        if (i == 0 || mood != PetMood.waiting) {
          await showPet(tester, BuiltinPet.mong, mood);
          await tester.pump(Duration(milliseconds: mood == PetMood.done ? 530 : 1150));
        } else {
          await tester.pump(const Duration(milliseconds: 4600));
        }
        final current = painter(tester);
        final playback = current.playback;
        if (playback != null) {
          expect(playback.steps.map((s) => s.sheet.motion), contains(current.mongMotion));
        }
        if (current.mongMotion != MongMotion.of(mood).first) {
          expect((current.image.width, current.image.height), (1448, 1086));
        }
        frames.add(Object.hashAll(await pixels(tester)));
        if (mood == PetMood.done) {
          await tester.pump(const Duration(seconds: 1));
          expect(debugPetClocksRunning, 0);
        }
      }
      expect(frames.take(4).toSet(), hasLength(4));
      expect(frames[4], isNot(frames[3]));
    });
  }

  testWidgets('동작 줄이기에서는 몽이가 모든 상태에서 기존 정지 자세만 유지한다', (tester) async {
    for (final mood in PetMood.values) {
      await showPet(tester, BuiltinPet.mong, mood, reduce: true);
      final image = painter(tester).image;
      if (mood == PetMood.idle || mood == PetMood.working) expect((image.width, image.height), (1024, 512));
      expect(painter(tester).mongMotion, isNull);
      expect(debugPetClocksRunning, 0);
      final frame = await pixels(tester);
      expect(frame[(68 * 136 + 68) * 4 + 3], greaterThan(220));
      await tester.pump(const Duration(seconds: 3));
      expect(await pixels(tester), equals(frame));
    }
  });
  testWidgets('몽이는 대기 중 앞발로 두 번 톡톡 신호를 보낸다', (tester) async {
    await showPet(tester, BuiltinPet.mong, PetMood.waiting, reduce: true);
    final clock = ValueNotifier(0.0);
    addTearDown(clock.dispose);
    final active = CrewPainter(
      pet: BuiltinPet.mong,
      mood: PetMood.waiting,
      image: painter(tester).image,
      clock: clock,
      start: 0,
    );
    for (final t in [0.0, .84, 1.3, 1.37, 2.94]) {
      clock.value = t;
      final recorder = ui.PictureRecorder();
      active.paint(Canvas(recorder), const Size.square(640));
      final picture = recorder.endRecording();
      await tester.runAsync(() async {
        final image = await picture.toImage(640, 640);
        try {
          final rgba = (await image.toByteData())!;
          final alpha = rgba.getUint8((269 * 640 + 550) * 4 + 3);
          expect(alpha, t == .84 || t == 1.37 ? greaterThan(180) : equals(0), reason: '시간 $t');
        } finally {
          image.dispose();
          picture.dispose();
        }
      });
    }
  });
  for (final pet in BuiltinPet.values) {
    testWidgets('${pet.name} 네 상태 모두 움직이고 완료 후에는 한 번만 뛴다', (tester) async {
      for (final mood in PetMood.values) {
        await showPet(tester, pet, mood);
        final before = await pixels(tester);
        await tester.pump(const Duration(milliseconds: 530));
        final after = await pixels(tester);
        expect(after, isNot(equals(before)), reason: mood.name);
        expect(after.where((e) => e != 0).length, greaterThan(10000));
        await tester.pump(const Duration(seconds: 2));
        expect(debugPetClocksRunning, mood == PetMood.done ? 0 : 1);
      }
    });
  }
  testWidgets('144Hz 화면에서도 작업 중 펫은 박자대로 초당 24장 안팎만 그린다', (tester) async {
    tester.view.display.refreshRate = 144;
    addTearDown(tester.view.display.resetRefreshRate);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await showPet(tester, BuiltinPet.values.first, PetMood.working);
    await tester.pump();
    var frames = 0;
    double time() => painter(tester).seconds;
    for (var i = 0; i < 144; i++) {
      final before = time();
      await tester.pump(const Duration(microseconds: 6944));
      if (time() != before) frames++;
    }
    expect(frames, inInclusiveRange(23, 25));
    await tester.pumpWidget(const SizedBox());
  });

  for (final pet in BuiltinPet.values) {
    testWidgets('${pet.name} 작업 중에도 박자(초당 24장)로 그리고 포커스를 잃으면 즉시 멈춘다', (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
      Future<void> show(PetMood mood) => showPet(tester, pet, mood);
      Future<int> count() async {
        var frames = 0;
        double time() => painter(tester).seconds;
        for (var i = 0; i < 60; i++) {
          final before = time();
          await tester.pump(const Duration(microseconds: 16667));
          if (time() != before) frames++;
        }
        return frames;
      }

      final beat = inInclusiveRange(23, 25);
      await show(PetMood.idle);
      expect(await count(), beat);
      await show(PetMood.working);
      expect(await count(), beat);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      expect(debugPetClocksRunning, 0);
      final frozen = painter(tester).seconds;
      expect(await count(), 0);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(painter(tester).seconds, closeTo(frozen, .001));
      expect(await count(), beat);
      await tester.pump(const Duration(seconds: 31));
      expect(await count(), 0);
      expect(tester.binding.hasScheduledFrame, isFalse);
      await tester.tapAt(Offset.zero);
      await tester.pump(const Duration(milliseconds: 100));
      expect(await count(), beat);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      expect(await count(), 0);
      expect(debugPetClocksRunning, 0);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
