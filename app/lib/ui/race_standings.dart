import 'package:material_ui/material_ui.dart';

import '../theme/tokens.dart';

class RaceHeading extends StatelessWidget {
  const RaceHeading(this.title, {super.key, this.color});
  final Color? color;
  final String title;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < 2; i++)
          Transform(
            transform: Matrix4.skewX(-.32),
            alignment: Alignment.center,
            child: Container(
              width: 4,
              height: 13,
              color: color ?? p.brand,
              margin: const EdgeInsets.only(left: 3),
            ),
          ),
        const SizedBox(width: 9),
        Flexible(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: F.title(size: 15, weight: 650, color: p.fg),
          ),
        ),
      ],
    );
  }
}
