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
        painter.paint(canvas, Size.square(MongSheet.side.toDouble()));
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

  test('몽이는 확대용 원화 해상도를 보존하고 달리거나 구를 때 초당 60장을 쓴다', () {
    expect(MongSheet.side, greaterThanOrEqualTo(448));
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

  test('몽이의 네 상태와 모든 동작은 전용 시트가 있고 한 장이 4096픽셀을 넘지 않는다', () {
    final paths = <String>{};
    for (final mood in PetMood.values) {
      for (final motion in MongMotion.of(mood)) {
        final sheet = MongSheet(motion);
        expect(sheet.mood, mood);
        var total = 0;
        for (var page = 0; page < sheet.pages; page++) {
          final part = MongSheet(motion, page: page);
          expect(paths.add(part.path), isTrue);
          expect(part.first, total);
          expect(part.columns * MongSheet.side, lessThanOrEqualTo(4096));
          expect(part.rows * MongSheet.side, lessThanOrEqualTo(4096));
          expect(part.columns * part.rows, greaterThanOrEqualTo(part.count));
          expect(File(part.path).existsSync(), isTrue, reason: part.path);
          total += part.count;
        }
        expect(total, sheet.frames);
        expect(sheet.index(0), 0);
        expect(sheet.index(-.1), 0);
        for (int i = 0; i < sheet.frames; i++) {
          expect(sheet.index(i / sheet.fps), i, reason: '${motion.name} $i');
        }
      }
    }
    expect(
      paths,
      Directory('assets/mong').listSync().whereType<File>().map((file) => file.path.replaceAll('\\', '/')).toSet(),
    );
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

  test('배포 시트의 시작과 중간, 끝, 자세 전환 직전과 직후가 원화 렌더링과 일치한다', () async {
    for (final motion in MongMotion.values) {
      final sheet = MongSheet(motion);
      final name = motion.row == null ? 'mong' : 'mong-actions';
      final codec = await ui.instantiateImageCodec(
        await File('assets/pets/$name-${sheet.mood.name}.png').readAsBytes(),
      );
      final original = (await codec.getNextFrame()).image;
      codec.dispose();
      for (var page = 0; page < sheet.pages; page++) {
        final part = MongSheet(motion, page: page);
        final image = await part.decode(rootBundle, 64);
        try {
          expect((image.width, image.height), (part.columns * 64, part.rows * 64));
          final pixels = (await image.toByteData())!;
          final samples = {
            part.first,
            part.first + part.count ~/ 2,
            part.first + part.count - 1,
            for (final frame in mongPoseChanges[motion]?.keys ?? const <int>[]) ...[frame - 1, frame],
          };
          for (final index in samples.where((i) => i >= part.first && i < part.first + part.count)) {
            final source = part.source(index, 64);
            final reference = await _reference(sheet, original, index);
            final rgba = (await reference.toByteData())!;
            reference.dispose();
            var count = 0, delta = 0, offset = 0;
            for (int y = source.top.toInt(); y < source.bottom; y++) {
              for (int x = source.left.toInt(); x < source.right; x++) {
                final src = 4 * (y * image.width + x);
                if (pixels.getUint8(src + 3) > 128) count++;
                for (int channel = 0; channel < 4; channel++) {
                  delta += (pixels.getUint8(src + channel) - rgba.getUint8(offset++)).abs();
                }
              }
            }
            expect(count, greaterThan(300), reason: '${motion.name} $index');
            // WebP 압축과 화면 배율에 따른 축소 차이를 허용한다.
            expect(delta / (offset * 255), lessThan(.035), reason: '${motion.name} $index');
          }
        } finally {
          image.dispose();
        }
      }
      original.dispose();
    }
  });

  testWidgets('빠른 전환 후 마지막 시트로 재생하고 시계가 멈추면 정지 원화를 쓴다', (tester) async {
    final clock = ValueNotifier(0.0);
    addTearDown(clock.dispose);
    Future<void> show(MongMotion motion, {bool still = false}) => tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(devicePixelRatio: 1.5),
        child: Center(
          child: crewPicture(
            BuiltinPet.mong,
            MongSheet(motion).mood,
            64,
            clock: still ? null : clock,
            mongMotion: motion,
          ),
        ),
      ),
    );
    await show(MongMotion.delivery);
    await show(MongMotion.tap);
    await show(MongMotion.bell);
    final loaded = find.byWidgetPredicate(
      (w) => w is CustomPaint && w.painter is CrewPainter && (w.painter! as CrewPainter).sheet != null,
    );
    for (var i = 0; i < 200 && loaded.evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    expect(loaded, findsOneWidget);
    final painter = tester.widget<CustomPaint>(loaded).painter! as CrewPainter;
    expect(painter.sheet!.motion, MongMotion.bell);
    expect(painter.image.width, painter.sheet!.columns * 96);
    clock.value = 1.0;
    await tester.pump();
    expect(painter.seconds, 1);
    clock.value = 1.24;
    await tester.pump();
    for (var i = 0; i < 200 && loaded.evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    final second = tester.widget<CustomPaint>(loaded).painter! as CrewPainter;
    expect(second.sheet!.page, 1);
    clock.value = 2.3;
    await tester.pump();
    expect((tester.widget<CustomPaint>(loaded).painter! as CrewPainter).image, same(painter.image));
    await show(MongMotion.bell, still: true);
    expect(second.image.debugDisposed, isTrue);
    expect(find.byType(MongPlayer), findsNothing);
    expect(painter.image.debugDisposed, isTrue);
  });
}
