import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/team_face.dart';

void main() {
  testWidgets('테마를 바꿔도 나와 팀원 12명의 번호를 유지하고 정적 이미지를 쓴다', (tester) async {
    for (final (palette, theme) in [
      (Palette.dark, 'basic'),
      (Palette.forestDark, 'forest'),
      (Palette.grandPrixDark, 'grand_prix'),
      (Palette.mugunghwaLight, 'mugunghwa'),
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(extensions: [palette]),
          themeAnimationDuration: Duration.zero,
          home: Wrap(
            children: [
              const TeamFace(null),
              TeamFacePicker(value: 5, onChanged: (_) {}),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      final rows = tester.getRect(find.byType(TeamFacePicker));
      expect(rows.height, 92);
      final images = tester.widgetList<Image>(find.byType(Image));
      expect(images.length, 13);
      final names = images.map((image) => ((image.image as ResizeImage).imageProvider as AssetImage).assetName);
      expect(names, [
        for (final id in ['me', ...List.generate(12, (i) => '$i')]) 'assets/faces/${theme}_$id.webp',
      ]);
    }
  });
}
