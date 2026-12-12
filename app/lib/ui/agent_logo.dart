// 에이전트 로고와 [+] 에이전트 목록 (DESIGN.md 4.8).
// 로고는 simple-icons(CC0) 그림이다. 출처는 assets/agents/SOURCES.md.

import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../api/agent.dart';
import '../theme/tokens.dart';
import 'new_session_dialog.dart' show pwMenuItemStyle, pwMenuStyle;

/// 제품 이름. 번역하지 않는다.
String agentName(Agent a) => switch (a) {
  Agent.claude => 'Claude Code',
  Agent.codex => 'Codex',
};

/// Claude 로고 색(브랜드 색). Codex(OpenAI) 로고는 글자색을 따른다(라이트·다크 모두 보이게).
const _claudeColor = Color(0xFFD97757);

class AgentLogo extends StatelessWidget {
  const AgentLogo(this.agent, {super.key, this.size = 13});
  final Agent agent;
  final double size;

  @override
  Widget build(BuildContext context) => SvgPicture.asset(
    'assets/agents/${agent.wire}.svg',
    width: size,
    height: size,
    semanticsLabel: agentName(agent),
    colorFilter: ColorFilter.mode(agent == Agent.claude ? _claudeColor : context.pal.fg2, BlendMode.srcIn),
  );
}

/// 누르면 Claude Code·Codex 목록을 여는 버튼. 고르면 [onStart]. 목록을 열기만 해서는 아무것도 시작하지 않는다.
class AgentMenu extends StatelessWidget {
  const AgentMenu({super.key, required this.onStart, required this.builder});
  final ValueChanged<Agent> onStart;

  /// 버튼. `toggle`을 누르면 목록이 열리고 닫힌다.
  final Widget Function(BuildContext context, VoidCallback toggle) builder;

  @override
  Widget build(BuildContext context) => MenuAnchor(
    style: pwMenuStyle(context, minWidth: 170),
    menuChildren: [
      for (final a in Agent.values)
        MenuItemButton(
          key: ValueKey('new-agent-menu-${a.wire}'),
          style: pwMenuItemStyle(context),
          leadingIcon: AgentLogo(a, size: 14),
          onPressed: () => onStart(a),
          child: Text(agentName(a)),
        ),
    ],
    builder: (context, controller, _) =>
        builder(context, () => controller.isOpen ? controller.close() : controller.open()),
  );
}
