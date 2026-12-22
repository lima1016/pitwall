import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/pet/crew_painter.dart';
import 'package:pitwall_app/pet/mong_motion.dart';
import 'package:pitwall_app/pet/mong_player.dart';
import 'package:pitwall_app/pet/mong_sheet.dart';
import 'package:pitwall_app/pet/pet_figure.dart';
import 'package:pitwall_app/pet/pet_mood.dart';
import 'package:pitwall_app/pet/pet_settings.dart';

import 'mong_poses.dart';

Future<ui.Image> _reference(MongSheet sheet, ui.Image original, int frame) async {
  final clock = ValueNotifier(frame / sheet.fps);
  final painter = CrewPainter(
    pet: BuiltinPet.mong,
    mood: sheet.mood,
    image: original,
    clock: clock,
    start: 0,
    mongMotion: sheet.motion,
  );
  final recorder = ui.PictureRecorder();
  painter.paint(Canvas(recorder), const Size.square(64));
  final picture = recorder.endRecording();
  clock.dispose();
  try {
    return await picture.toImage(64, 64);
  } finally {
    picture.dispose();
  }
}

// 그리기 명령을 검사할 때는 큰 원화 대신 빈 이미지 한 장을 공유한다.
Future<ui.Image> _placeholder() async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder);
  final picture = recorder.endRecording();
  final image = await picture.toImage(1, 1);
  picture.dispose();
  addTearDown(image.dispose);
  return image;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('크리스마스에는 모든 자세와 연결 장면에서 산타 원화와 눈밭만 그린다', () async {
    final original = await _placeholder();
    final decorations = await _placeholder();
    final clock = ValueNotifier(0.0);
    addTearDown(clock.dispose);
    for (final motion in MongMotion.values) {
      final sheet = MongSheet(motion);
      final steps = MongSheet.timeline(motion, continuing: sheet.mood != PetMood.done, christmas: true);
      for (final step in steps) {
        expect(step.sheet.originals, everyElement(startsWith('assets/pets/mong-santa')));
        for (final asset in step.sheet.originals) {
          expect(File(asset).existsSync(), isTrue, reason: asset);
        }
      }
      final painter = CrewPainter(
        pet: BuiltinPet.mong,
        mood: sheet.mood,
        image: original,
        clock: clock,
        start: 0,
        mongMotion: motion,
        christmas: decorations,
        playback: MongPlayback(steps, {for (final step in steps) for (final path in step.sheet.originals) path: original}),
      );
      for (var frame = 0; frame < (sheet.mood == PetMood.done ? 67 : 276); frame += 4) {
        clock.value = frame / 60;
        final canvas = TestRecordingCanvas();
        painter.paint(canvas, const Size.square(320));
        final sprites = canvas.invocations
            .where((call) => call.invocation.memberName == #drawImageRect)
            .map((call) => call.invocation.positionalArguments)
            .where((args) => args.first == decorations)
            .map((args) => (args[1] as Rect).center);
        final reason = '${motion.name} $frame번째 장';
        expect(sprites, hasLength(1), reason: '옷을 위에 덧그리지 않는다. $reason');
        expect(canvas.invocations.any((call) => call.invocation.memberName == #drawImageRect &&
            call.invocation.positionalArguments.first == original), isTrue, reason: reason);
      }
    }
  });

  test('몽이의 11가지 동작에서 자세가 바뀌기 직전과 직후의 몸 기울기가 시안과 같다', () async {
    final image = await _placeholder();
    final clock = ValueNotifier(0.0);
    addTearDown(clock.dispose);
    // 전환 프레임과 그 전후의 라디안 값. 소품의 별도 회전은 포함하지 않는다.
    for (final (motion, frame, before, after) in [
      (MongMotion.plush, 56, -0.0056, 0.0347),
      (MongMotion.roll, 83, -0.1956, -0.3066),
      (MongMotion.ball, 75, 0.0243, 0.0833),
      (MongMotion.typing, 60, 0.0058, 0.0001),
      (MongMotion.read, 68, 0.0, 0.0098),
      (MongMotion.bark, 32, -0.0429, 0.0547),
      (MongMotion.bell, 49, 0.0070, -0.0069),
      (MongMotion.beg, 22, 0.0086, 0.0551),
      (MongMotion.trophy, 23, -0.0336, 0.0150),
      (MongMotion.horn, 22, -0.0364, 0.0239),
      (MongMotion.frisbee, 28, -0.0036, -0.0256),
    ]) {
      final sheet = MongSheet(motion);
      final painter = CrewPainter(
        pet: BuiltinPet.mong,
        mood: sheet.mood,
        image: image,
        clock: clock,
        start: 0,
        mongMotion: motion,
      );
      for (final (index, angle) in [(frame - 1, before), (frame, after)]) {
        clock.value = index / sheet.fps;
        final canvas = TestRecordingCanvas();
        painter.paint(canvas, const Size.square(640));
        final turn = canvas.invocations.firstWhere((call) => call.invocation.memberName == #rotate);
        expect(turn.invocation.positionalArguments.first, closeTo(angle, .001), reason: '${motion.name} $index번째 장');
      }
    }
  });

  test('몽이는 원화 비율을 유지하고 11종은 시안의 네 자세를 순서대로 사용한다', () async {
    final image = await _placeholder();
    final clock = ValueNotifier(0.0);
    addTearDown(clock.dispose);
    for (final motion in MongMotion.values) {
      final sheet = MongSheet(motion);
      final painter = CrewPainter(
        pet: BuiltinPet.mong,
        mood: sheet.mood,
        image: image,
        clock: clock,
        start: 0,
        mongMotion: motion,
      );
      final cuts = mongPoseChanges[motion];
      var pose = 0;
      for (var i = 0; i < sheet.frames; i++) {
        pose = cuts?[i] ?? pose;
        final cells = <(int, int)>{};
        clock.value = i / sheet.fps;
        final canvas = TestRecordingCanvas();
        painter.paint(canvas, const Size.square(448));
        for (final call in canvas.invocations) {
          final args = call.invocation.positionalArguments;
          final reason = '${motion.name} $i번째 장';
          switch (call.invocation.memberName) {
            case #drawVertices || #skew || #transform:
              fail('$reason 원화 변형 ${call.invocation.memberName}');
            case #scale:
              if (args.length == 2 && args.last != null) expect(args.first, args.last, reason: reason);
            case #drawImageRect:
              final src = args[1] as Rect, dst = args[2] as Rect;
              expect(dst.width / src.width, closeTo(dst.height / src.height, .00001), reason: reason);
              // 앞발처럼 한 칸을 여러 번 그리는 경우에도 다른 자세를 겹치지 않는다.
              if (src.width > 300 && src.height > 300) {
                cells.add((src.center.dy ~/ 362, src.center.dx ~/ 362));
              }
          }
        }
        if (cuts != null) {
          expect(cells, {(motion.row!, pose)}, reason: '${motion.name} $i번째 장');
        }
      }
    }
  });

  test('몽이는 달리거나 구를 때 초당 60장을 쓴다', () {
    for (final motion in [
      MongMotion.roll,
      MongMotion.ball,
      MongMotion.delivery,
      MongMotion.beg,
      MongMotion.trophy,
      MongMotion.horn,
      MongMotion.frisbee,
    ]) {
      expect(MongSheet(motion).fps, 60, reason: motion.name);
    }
  });

  test('몽이의 윤곽 변화는 시안의 자세 전환에서만 크고 반복 경계에서는 작다', () async {
    final errors = <String>[];
    for (final motion in MongMotion.values) {
      final sheet = MongSheet(motion);
      final name = motion.row == null ? 'mong' : 'mong-actions';
      final codec = await ui.instantiateImageCodec(
        await File('assets/pets/$name-${sheet.mood.name}.png').readAsBytes(),
      );
      final original = (await codec.getNextFrame()).image;
      codec.dispose();
      final n = sheet.frames;
      ByteData? first, previous;
      for (var i = 0; i < n + (sheet.mood == PetMood.done ? 0 : 1); i++) {
        final image = await _reference(sheet, original, i % n);
        final rgba = (await image.toByteData())!;
        image.dispose();
        // 무작위로 뽑힌 한 동작만 검사하면 시작할 때 멈춰 있는 자세를 놓칠 수 있다.
        first ??= rgba;
        if (i == sheet.index(.53)) {
          expect(Uint8List.sublistView(rgba), isNot(equals(Uint8List.sublistView(first))), reason: motion.name);
        }
        if (previous != null) {
          var delta = 0;
          for (var j = 0; j < rgba.lengthInBytes; j++) {
            delta += (rgba.getUint8(j) - previous.getUint8(j)).abs();
          }
          final change = delta / (255 * rgba.lengthInBytes);
          // 원화 자체가 바뀌는 순간(시안 최대 13.2%)과 그 외의 이동·회전은 구분한다.
          final newPose = mongPoseChanges[motion]?.containsKey(i) ?? false;
          if (change > (newPose ? .14 : .05)) {
            errors.add('${motion.name} $i번째 장 ${change.toStringAsFixed(4)}');
          }
        }
        previous = rgba;
      }
      original.dispose();
    }
    expect(errors, isEmpty);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('몽이의 네 상태와 모든 동작은 자기 상태에 속하고 프레임 번호가 시간과 맞는다', () {
    for (final mood in PetMood.values) {
      for (final motion in MongMotion.of(mood)) {
        final sheet = MongSheet(motion);
        expect(sheet.mood, mood);
        expect(sheet.index(0), 0);
        expect(sheet.index(-.1), 0);
        for (int i = 0; i < sheet.frames; i++) {
          expect(sheet.index(i / sheet.fps), i, reason: '${motion.name} $i');
        }
      }
    }
  });

  test('미리 그린 동작 시트를 앱에 싣지 않는다', () {
    // 재생 중 큰 시트를 계속 디코딩해 GPU로 올리면 NVIDIA 드라이버가 죽었다(2026-12-20 크래시 덤프).
    expect(Directory('assets/mong').existsSync(), isFalse);
    expect(File('pubspec.yaml').readAsStringSync(), isNot(contains('assets/mong/')));
  });

  test('완료는 1.1초 마지막 장에서 멈추고 반복 동작은 정확한 시점에 돌아온다', () {
    for (final motion in MongMotion.of(PetMood.done)) {
      final sheet = MongSheet(motion);
      expect(sheet.index(1.1), sheet.frames - 1);
      expect(sheet.index(4.6), sheet.frames - 1);
    }
    expect(MongSheet(MongMotion.tap).index(4.6), 0);
    expect(MongSheet(MongMotion.bark).index(2.3), 0);
    expect(MongSheet(MongMotion.delivery).index(1.15), 0);
    expect(MongSheet(MongMotion.nap).index(1), 24);
  });

  testWidgets('재생하는 동안 연결 구간과 동작 구간을 지나도 원화를 다시 읽지 않는다', (tester) async {
    imageCache.clear();
    final bundle = _CountingBundle();
    final clock = ValueNotifier(0.0);
    addTearDown(clock.dispose);
    Future<void> show(MongMotion motion, double start) => tester.pumpWidget(
      DefaultAssetBundle(
        bundle: bundle,
        child: MediaQuery(
          data: const MediaQueryData(devicePixelRatio: 1.5),
          child: Center(
            child: crewPicture(
              BuiltinPet.mong,
              MongSheet(motion).mood,
              64,
              clock: clock,
              start: start,
              continuing: start > 0,
              mongMotion: motion,
            ),
          ),
        ),
      ),
    );
    await show(MongMotion.bell, 0);
    await _untilLive(tester);
    final loaded = bundle.assets.toList();
    expect(loaded, isNotEmpty);

    final seen = <MongLink?>{};
    for (var t = 0.0; t < MongMotion.cycle; t += .05) {
      clock.value = t;
      await tester.pump();
      seen.add(_live(tester).frame().$1.link);
    }
    await show(MongMotion.tap, MongMotion.cycle);
    for (var t = MongMotion.cycle; t < 2 * MongMotion.cycle; t += .05) {
      clock.value = t;
      await tester.pump();
      seen.add(_live(tester).frame().$1.link);
    }
    expect(seen, containsAll(<MongLink?>[null, MongLink.bell, MongLink.tap]));
    expect(bundle.assets, loaded, reason: '같은 상태의 원화는 한 번만 읽는다');
    expect(loaded.toSet().length, loaded.length);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('그리던 원화는 몽이가 사라지면 해제하고 시계가 멈추면 정지 원화를 쓴다', (tester) async {
    final clock = ValueNotifier(1.0);
    addTearDown(clock.dispose);
    Future<void> show({bool still = false}) => tester.pumpWidget(
      Center(
        child: crewPicture(BuiltinPet.mong, PetMood.waiting, 64, clock: still ? null : clock, mongMotion: MongMotion.bell),
      ),
    );
    await show();
    await _untilLive(tester);
    final images = _live(tester).playback!.originals.values.toList();
    expect(images, isNotEmpty);
    await show(still: true);
    expect(find.byType(MongPlayer), findsNothing);
    expect(images.every((image) => image.debugDisposed), isTrue);
  });
}

CrewPainter _live(WidgetTester tester) => tester
    .widget<CustomPaint>(find.byWidgetPredicate((w) => w is CustomPaint && w.painter is CrewPainter && (w.painter! as CrewPainter).playback != null))
    .painter! as CrewPainter;

Future<void> _untilLive(WidgetTester tester) async {
  final live = find.byWidgetPredicate((w) => w is CustomPaint && w.painter is CrewPainter && (w.painter! as CrewPainter).playback != null);
  for (var i = 0; i < 200 && live.evaluate().isEmpty; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump();
  }
  expect(live, findsOneWidget);
}

/// 원화를 몇 번 읽는지 센다.
class _CountingBundle extends CachingAssetBundle {
  final assets = <String>[];

  @override
  Future<ByteData> load(String key) => rootBundle.load(key);

  @override
  Future<ui.ImmutableBuffer> loadBuffer(String key) {
    if (key.startsWith('assets/')) assets.add(key);
    return rootBundle.loadBuffer(key);
  }
}
