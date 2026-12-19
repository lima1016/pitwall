part of 'team_channel.dart';

List<String> _conflicts(List<Session> members) {
  final paths = <String, List<String>>{};
  for (final s in members) {
    if (s.status != Status.working) continue;
    final hit = RegExp(r'^(Edit|Write|MultiEdit|NotebookEdit): (.+)$').firstMatch(s.currentActivity ?? '');
    if (hit == null || hit[2]!.endsWith('…')) continue;
    var file = hit[2]!.replaceAll('\\', '/');
    if (!file.startsWith('/') && !RegExp(r'^[a-zA-Z]:/').hasMatch(file)) {
      file = '${s.workspace.replaceAll('\\', '/')}/$file';
    }
    if (RegExp(r'^[a-zA-Z]:/').hasMatch(file)) file = file.toLowerCase();
    (paths[Uri.file(file).normalizePath().path] ??= []).add(s.name);
  }
  return [
    for (final e in paths.entries)
      if (e.value.length > 1) '${e.value.join(', ')} · ${Uri.decodeComponent(e.key.split('/').last)}',
  ];
}

extension _Tools on _TeamChannelScreenState {
  void _terminal(Session s) {
    final controller = c;
    showDialog<void>(
      context: context,
      builder: (ctx) => ListenableBuilder(
        listenable: controller.content,
        builder: (context, _) {
          final current = controller.board.byKey(s.key);
          return Dialog(
            key: ValueKey('team-terminal-${s.key}'),
            backgroundColor: context.pal.panel,
            child: SizedBox(
              width: 900,
              height: 560,
              child: Column(
                children: [
                  Row(
                    children: [
                      const SizedBox(width: 14),
                      Expanded(child: Text(s.name)),
                      CloseButton(onPressed: () => Navigator.pop(ctx)),
                    ],
                  ),
                  Expanded(
                    child: TerminalPane(
                      hub: controller.pty,
                      tag: s.key,
                      agent: s.agent,
                      workspace: s.workspace,
                      autofocus: false,
                      readOnly: current == null || current.team != s.team || controller.status != ConnectionStatus.open,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  void _showRoster() {
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        child: SizedBox(
          width: 300,
          height: 520,
          child: ListenableBuilder(
            listenable: Listenable.merge([teams, c.content]),
            builder: (context, _) => mounted ? _roster() : const SizedBox(),
          ),
        ),
      ),
    );
  }

  Widget _roster() {
    final p = context.pal;
    final list = teams.messages(widget.teamId);
    final team = teams.team(widget.teamId);
    final members = _members;
    bool pending(Session s) =>
        s.status == Status.needsPermission ||
        s.status == Status.needsInput ||
        list.any((m) => m.deliveries[s.id] == DeliveryState.pasted);
    int rank(Session s) => pending(s)
        ? 0
        : s.status == Status.working
        ? 1
        : 2;
    members.sort((a, b) => rank(a).compareTo(rank(b)));
    return Container(
      key: const ValueKey('team-roster'),
      decoration: BoxDecoration(
        color: p.panel,
        border: Border(left: BorderSide(color: p.line)),
      ),
      child: ListView(
        padding: const EdgeInsets.all(14),
        children: [
          Text('${L.teamRoster}  ${members.length}', style: F.title(size: 14, weight: 650, color: p.fg)),
          for (final s in members)
            LiveSession(
              session: s,
              controller: c,
              builder: (ctx, s) {
                final profile = team?.profiles[s.key];
                final waiting = list
                    .where((m) => [DeliveryState.held, DeliveryState.queued].contains(m.deliveries[s.id]))
                    .length;
                final needs = pending(s);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Divider(height: 28, color: p.line),
                    Row(
                      children: [
                        Expanded(
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(
                                  child: _MemberPill(session: s, face: _faceOf(s.id), onTap: () => c.peekMember(s)),
                                ),
                                if (team?.leader != null && team?.leader == s.key) const TeamLeaderBadge(),
                              ],
                            ),
                          ),
                        ),
                        PwIconButton(
                          icon: Icons.edit_outlined,
                          tooltip: L.teamRoleEdit,
                          onPressed: () => _edit(s, profile?.duty),
                        ),
                      ],
                    ),
                    if (profile?.duty case final duty?)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Tooltip(
                          message: duty,
                          child: Text(
                            duty,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: F.text(size: 12, color: p.fg),
                          ),
                        ),
                      ),
                    const SizedBox(height: 7),
                    if (needs)
                      TextButton(
                        onPressed: () => _terminal(s),
                        child: Text(
                          '${s.pending == null ? L.teamUnsent : L.teamNeeds} · ${L.teamInline}',
                          style: F.text(size: 11, color: p.hot),
                        ),
                      )
                    else if (s.status == Status.working)
                      Text(
                        teamActivityText(s.currentActivity),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: F.text(size: 12, color: p.run),
                      ),
                    if (waiting > 0)
                      Text(L.teamWaitingCount(waiting), style: F.text(size: 12, color: p.hot)),
                    if (s.contextPercent case final percent?)
                      Tooltip(
                        message: L.contextTip(percent),
                        child: Text('${L.detailContext} $percent%', style: F.text(size: 11, color: p.muted)),
                      ),
                  ],
                );
              },
            ),
        ],
      ),
    );
  }

  Future<void> _edit(Session s, String? duty) async {
    final id = widget.teamId;
    var value = duty ?? '';
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => PwDialog(
        title: '${s.name} · ${L.teamRoleEdit}',
        onClose: () => Navigator.pop(ctx),
        actions: [PwButton(label: L.tabRenameSave, onPressed: () => Navigator.pop(ctx, value))],
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextFormField(
              initialValue: value,
              maxLength: 500,
              minLines: 2,
              maxLines: 5,
              onChanged: (v) => value = v,
              decoration: InputDecoration(hintText: L.teamMemberDuty),
            ),
            Text(L.teamNext),
          ],
        ),
      ),
    );
    if (result == null || !mounted) return;
    try {
      await c.setDuty(id, s, result);
    } catch (e) {
      if (mounted) {
        _error = L.teamFailed(c.errorText(e));
        _changed();
      }
    }
  }

  Future<void> _save(Team team, List<Session> members) async {
    final snapshot = TeamTemplate.capture(team, members);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => PwDialog(
        title: L.teamSaveTemplate,
        onClose: () => Navigator.pop(ctx),
        actions: [PwButton(label: L.tabRenameSave, onPressed: () => Navigator.pop(ctx, true))],
        child: Text('${team.name} · ${members.map((s) => s.name).join(", ")}\n${L.teamSaveInfo}'),
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await snapshot.save(SettingsStore.forEnvironment());
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(L.teamSaved)));
    } catch (_) {
      if (mounted) {
        _error = L.teamSaveFailed;
        _changed();
      }
    }
  }

  void _queue() {
    final id = widget.teamId;
    final controller = c;
    final names = {for (final s in _members) s.id: s.name};
    var fetch = controller.teamQueue(id);
    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) => PwDialog(
          title: L.teamQueue,
          onClose: () => Navigator.pop(ctx),
          actions: [
            IconButton(
              icon: const Icon(Icons.refresh),
              onPressed: () => refresh(() {
                fetch = controller.teamQueue(id);
              }),
            ),
          ],
          child: FutureBuilder<List<QueueEntry>>(
            future: fetch,
            builder: (ctx, snap) {
              if (snap.hasError) return Text(L.teamQueueFail);
              if (snap.connectionState != ConnectionState.done) return const Center(child: RunSpinner());
              final entries = snap.data!;
              if (entries.isEmpty) return Text(L.teamEmptyQueue);
              return SizedBox(
                height: 300,
                child: ListView.builder(
                  itemCount: entries.length,
                  itemBuilder: (context, i) {
                    final item = entries[i];
                    return ListTile(
                      title: Text(
                        '${names[item.session] ?? item.session} · ${L.teamDelivery(item.held ? DeliveryState.held : DeliveryState.queued)}',
                      ),
                      subtitle: Text(item.text, maxLines: 3, overflow: TextOverflow.ellipsis),
                      trailing: IconButton(
                        tooltip: L.permCancel,
                        icon: const Icon(Icons.cancel_outlined),
                        onPressed: () {
                          refresh(() {
                            fetch = controller.cancelTeam(id, item).then((_) => controller.teamQueue(id));
                          });
                        },
                      ),
                    );
                  },
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
