import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../i18n/strings.dart';
import '../theme/tokens.dart';
import 'agent_logo.dart';
import 'common.dart';

/// 응답을 기다리는 새 세션의 탭 자리. 누를 것이 없고 움직이지 않는다. 시작 그림은 테마마다 다르다([StatusGlyph]).
class StartingTab extends StatelessWidget {
  const StartingTab(this.agent, {super.key});
  final Agent agent;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const StatusGlyph(Status.starting, size: 12),
          const SizedBox(width: S.s1 + 2),
          AgentLogo(agent, size: 12),
          const SizedBox(width: S.s1 + 1),
          Text(L.tabStarting, style: F.text(size: 12.5, weight: 510, color: context.pal.muted)),
        ],
      ),
    ),
  );
}
