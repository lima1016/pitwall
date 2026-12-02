// 큰 화면 가운데의 알림 (왼쪽 "알림"을 골랐을 때).

import 'package:material_ui/material_ui.dart';

import '../../state/jira_notices.dart';
import '../../state/jira_workspace.dart';
import '../jira_view.dart' show JiraNoticeList;

class JiraNoticesPane extends StatelessWidget {
  const JiraNoticesPane({super.key, required this.jira, required this.ws});
  final JiraNotices jira;
  final JiraWorkspaceController ws;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
    child: JiraNoticeList(jira: jira),
  );
}
