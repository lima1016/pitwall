// app/에서 cwebp를 PATH에 넣고 flutter test --no-pub tool/render_mong.dart 로 다시 만든다.
// 앱 빌드와 실행에는 인코더가 필요 없다.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/pet/crew_painter.dart';
import 'package:pitwall_app/pet/mong_motion.dart';
import 'package:pitwall_app/pet/mong_sheet.dart';
import 'package:pitwall_app/pet/pet_settings.dart';

Future<ui.Image> _load(String name) async {
  final bytes = await File('assets/pets/$name.png').readAsBytes();
  final codec = await ui.instantiateImageCodec(bytes);
  try {
    return (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
}

void main() {
  for (final motion in MongMotion.values) {
    test('몽이 동작 ${motion.name}', () async {
      final sheet = MongSheet(motion);
      final name = motion.row == null ? 'mong' : 'mong-actions';
      final original = await _load('$name-${sheet.mood.name}');
      final clock = ValueNotifier(0.0);
      final painter = CrewPainter(
        pet: BuiltinPet.mong,
        mood: sheet.mood,
        image: original,
        clock: clock,
        start: 0,
        mongMotion: motion,
      );
      try {
        for (var page = 0; page < sheet.pages; page++) {
          await _paint(MongSheet(motion, page: page), (canvas, i) {
            clock.value = i / sheet.fps;
            painter.paint(canvas, const ui.Size.square(MongSheet.side * 1.0));
          });
        }
      } finally {
        clock.dispose();
        original.dispose();
      }
    }, timeout: const Timeout(Duration(minutes: 3)));
  }

  test('몽이 연결 구간', () async {
    final images = <String, ui.Image>{};
    Future<ui.Image> get(String name) async => images[name] ??= await _load(name);
    try {
      for (final link in MongLink.values) {
        final sheet = MongSheet(link.from, link: link);
        final mood = sheet.mood.name;
        final painter = MongLinkPainter(
          await get('mong-$mood'),
          await get('mong-actions-$mood'),
          await get('mong-actions-waiting'),
        );
        await _paint(sheet, (canvas, i) {
          canvas.scale(MongSheet.side / 640);
          painter.paint(canvas, link, (i - link.before) / link.fps);
        });
      }
    } finally {
      for (final image in images.values) {
        image.dispose();
      }
    }
  }, timeout: const Timeout(Duration(minutes: 5)));
}

Future<void> _paint(MongSheet sheet, void Function(ui.Canvas, int) paint) async {
  const side = MongSheet.side;
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  for (var i = sheet.first; i < sheet.first + sheet.count; i++) {
    final tile = sheet.source(i, side);
    canvas.save();
    canvas.clipRect(tile, doAntiAlias: false);
    canvas.translate(tile.left, tile.top);
    paint(canvas, i);
    canvas.restore();
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(sheet.columns * side, sheet.rows * side);
  picture.dispose();
  final temp = await Directory.systemTemp.createTemp('pitwall-mong-');
  try {
    final file = File('${temp.path}/sheet.png');
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    await file.writeAsBytes(Uint8List.sublistView(data!));
    final out = File(sheet.path);
    await out.parent.create(recursive: true);
    final result = await Process.run('cwebp', [
      '-quiet',
      '-mt',
      '-q',
      '95',
      '-sharp_yuv',
      '-alpha_q',
      '100',
      file.path,
      '-o',
      out.path,
    ]);
    if (result.exitCode != 0) throw StateError(result.stderr.toString());
    debugPrint('${sheet.path} ${sheet.count}장 ${out.lengthSync()}바이트');
  } finally {
    image.dispose();
    await temp.delete(recursive: true);
  }
}
