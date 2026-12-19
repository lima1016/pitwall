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

void main() {
  test('몽이 전 동작을 배포용 시트로 그린다', () async {
    final temp = await Directory.systemTemp.createTemp('pitwall-mong-');
    try {
      final file = File('${temp.path}/sheet.png');
      for (final motion in MongMotion.values) {
        final sheet = MongSheet(motion);
        final name = motion.row == null ? 'mong' : 'mong-actions';
        final data = await File('assets/pets/$name-${sheet.mood.name}.png').readAsBytes();
        final codec = await ui.instantiateImageCodec(data);
        final original = (await codec.getNextFrame()).image;
        codec.dispose();
        try {
          for (var page = 0; page < sheet.pages; page++) {
            final part = MongSheet(motion, page: page);
            await _paint(part, original, file);
            final out = File(part.path);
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
            debugPrint('${part.path} ${part.count}장 ${out.lengthSync()}바이트');
          }
        } finally {
          original.dispose();
        }
      }
    } finally {
      await temp.delete(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 10)));
}

Future<void> _paint(MongSheet sheet, ui.Image original, File file) async {
  final clock = ValueNotifier(0.0);
  final painter = CrewPainter(
    pet: BuiltinPet.mong,
    mood: sheet.mood,
    image: original,
    clock: clock,
    start: 0,
    mongMotion: sheet.motion,
  );
  const side = MongSheet.side;
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  for (var i = sheet.first; i < sheet.first + sheet.count; i++) {
    final tile = sheet.source(i, side);
    clock.value = i / sheet.fps;
    canvas.save();
    canvas.clipRect(tile, doAntiAlias: false);
    canvas.translate(tile.left, tile.top);
    painter.paint(canvas, tile.size);
    canvas.restore();
  }
  clock.dispose();
  final picture = recorder.endRecording();
  final image = await picture.toImage(sheet.columns * side, sheet.rows * side);
  picture.dispose();
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    await file.writeAsBytes(Uint8List.sublistView(data!));
  } finally {
    image.dispose();
  }
}
