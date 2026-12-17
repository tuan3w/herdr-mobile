import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../../data/models/herdr_models.dart';
import '../../../data/models/machine_layout.dart';
import '../../../data/repositories/machine_connection.dart';
import 'approval_button.dart';
import 'start_mux_button.dart';
import '../../../data/words/place_name.dart';

import 'package:herdr_mobile/ui/core/kit.dart';

import '../create/management_sheets.dart';
import '../create/new_agent_session_screen.dart';
import '../files/files_navigation.dart';
import 'closed_worktrees.dart';
import 'machine_pane_rows.dart';
import 'machine_removal.dart';
import 'machine_repo_section.dart';

/// Everything running on one machine: workspaces (herdr's order) → tabs
/// (newest first) → panes.
class MachineScreen extends StatelessWidget {
  const MachineScreen({super.key, required this.machine});

  final MachineConnection machine;

  @override
  Widget build(BuildContext context) => ChangeNotifierProvider.value(value: machine, child: const _MachineView());
}

class _MachineView extends StatefulWidget {
  const _MachineView();

  @override
  State<_MachineView> createState() => _MachineViewState();
}

class _MachineViewState extends State<_MachineView> {
  /// Workspaces the person opened or closed by hand. Kept here, not in the
  /// list items, because a virtualized list drops off-screen item state.
  final _toggled = <String, bool>{};

  /// Workspaces whose pane list was lifted past the cap.
  final _showAll = <String>{};

  /// Open by default when something here needs a look, or when there is little
  /// to scroll. [key] is a workspace id or a repo key.
  bool _isOpen(String key, AgentStatus status, int sections) =>
      _toggled[key] ?? (sections <= 4 || status == AgentStatus.blocked || status == AgentStatus.done);

  /// Removes the machine and leaves: a removed machine has no screen to stay on.
  Future<void> _remove(BuildContext context, MachineConnection machine) async {
    final navigator = Navigator.of(context);
    final removed = await confirmRemoveMachine(context, machine.profile);
    if (removed && navigator.mounted) navigator.pop();
  }

  @override
  void initState() {
    super.initState();
    // Branches are decoration read once on arrival and on pull-to-refresh: no
    // timer, no subscription.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(context.read<MachineConnection>().loadBranches(every: true));
    });
  }

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final machine = context.watch<MachineConnection>();
    final snap = machine.snapshot;
    final items = machineLayout(snap, machine.places, machine.keeperPanes.keys.toSet());
    final state = machine.state;
    final approval = machine.approvalUrl;

    final loud = state == LinkState.attention || state == LinkState.approval;
    final subtitle = Row(
      children: [
        LinkDot(state: state),
        const SizedBox(width: Gap.sm),
        Expanded(
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: state.label,
                  style: Type.secondary.copyWith(color: loud ? ds.blockedText : ds.textSecondary),
                ),
                if (snap.version.isNotEmpty)
                  TextSpan(
                    text: ' · ${machine.profile.backend.label} ${snap.version}',
                    style: Type.secondary.copyWith(color: ds.textMuted),
                  ),
              ],
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Type.secondary,
          ),
        ),
      ],
    );

    return Scaffold(
      backgroundColor: ds.bg,
      body: AppRefresh(
        onRefresh: () async {
          if (machine.isLive) {
            await machine.refresh();
            unawaited(machine.loadBranches(every: true));
          } else {
            machine.retry();
          }
        },
        edgeOffset: SliverLargeTitle.extent(context, hasSubtitle: true),
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverLargeTitle.back(
              title: machine.profile.label,
              subtitle: subtitle,
              actions: [
                if (machineSupportsFiles(machine))
                  CircleButton(
                    icon: HerdrIcons.folder,
                    tooltip: 'Browse files',
                    onPressed: () => openFileBrowser(context, machine),
                  ),
                CircleButton(
                  icon: LucideIcons.plus,
                  tooltip: 'New agent session',
                  onPressed: machine.isLive ? () => unawaited(openNewAgentSession(context, machine: machine)) : null,
                ),
              ],
            ),
            if (machine.muxDown)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(Gap.gutter, Gap.xs, Gap.gutter, Gap.xs),
                  child: StatusPanel(
                    color: state.color(ds),
                    icon: LucideIcons.serverCrash,
                    message:
                        '${machine.profile.backend.label} isn’t running on this machine. Start it to bring the agents back.',
                    trailing: StartMuxButton(machine: machine),
                  ),
                ),
              )
            else if (machine.error != null && !machine.isLive)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(Gap.gutter, Gap.xs, Gap.gutter, Gap.xs),
                  child: StatusPanel(
                    color: state.color(ds),
                    icon: LucideIcons.cloudOff,
                    message: machine.error,
                    // A changed host key is not cured by trying again: the way out is Remove, under
                    // the whole sentence (it says when to use it, and must not be cut to make room).
                    messageMaxLines: hostKeyChanged(machine) ? null : 3,
                    trailing: hostKeyChanged(machine)
                        ? null
                        : AppButton(
                            label: 'Retry',
                            kind: AppButtonKind.secondary,
                            compact: true,
                            onPressed: machine.retry,
                          ),
                    footer: hostKeyChanged(machine)
                        ? Align(
                            alignment: Alignment.centerLeft,
                            child: AppButton(
                              label: 'Remove',
                              kind: AppButtonKind.secondary,
                              compact: true,
                              onPressed: () => unawaited(_remove(context, machine)),
                            ),
                          )
                        : null,
                  ),
                ),
              ),
            if (machine.logoutStops case final stops? when machine.isLive)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(Gap.gutter, Gap.xs, Gap.gutter, Gap.xs),
                  child: StatusPanel(
                    color: ds.textSecondary,
                    icon: LucideIcons.info,
                    message:
                        'herdr-core stops when your last login on this machine ends. '
                        'Run: sudo loginctl enable-linger ${stops.user ?? r'$USER'}',
                  ),
                ),
              ),
            if (approval != null)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(Gap.gutter, Gap.xs, Gap.gutter, Gap.xs),
                  child: StatusPanel(
                    color: ds.blocked,
                    icon: LucideIcons.shieldCheck,
                    title: 'Approve this sign-in',
                    message: 'Tailscale needs you to approve this sign-in.',
                    footer: Align(
                      alignment: Alignment.centerLeft,
                      child: ApprovalButton(url: approval),
                    ),
                  ),
                ),
              ),
            if (snap.workspaces.isEmpty && machine.isLive)
              SliverFillRemaining(
                hasScrollBody: false,
                child: EmptyState(
                  title: 'No workspaces',
                  message: !machine.profile.backend.hasBridge
                      ? 'Start an agent in ${machine.profile.backend.label} and it will show up here.'
                      : 'Create a workspace in herdr and it will show up here.',
                ),
              )
            else
              SliverList.builder(
                itemCount: items.length,
                itemBuilder: (_, i) => switch (items[i]) {
                  WorkspaceItem(:final workspace, :final panes) => _WorkspaceSection(
                    key: ValueKey(workspace.id),
                    machine: machine,
                    workspace: workspace,
                    panes: panes,
                    open: _isOpen(workspace.id, workspace.status, items.length),
                    showAll: _showAll.contains(workspace.id),
                    onToggle: () =>
                        setState(() => _toggled[workspace.id] = !_isOpen(workspace.id, workspace.status, items.length)),
                    onShowAll: () => setState(() => _showAll.add(workspace.id)),
                  ),
                  final RepoItem repo => MachineRepoSection(
                    key: ValueKey(repo.group.repoKey),
                    machine: machine,
                    item: repo,
                    open: _isOpen(repo.group.repoKey, repo.status, items.length),
                    onToggle: () => setState(
                      () => _toggled[repo.group.repoKey] = !_isOpen(repo.group.repoKey, repo.status, items.length),
                    ),
                    showAll: _showAll.contains,
                    onShowAll: (id) => setState(() => _showAll.add(id)),
                  ),
                },
              ),
            SliverToBoxAdapter(child: SizedBox(height: Gap.xxl + MediaQuery.paddingOf(context).bottom)),
          ],
        ),
      ),
    );
  }
}

class _WorkspaceSection extends StatelessWidget {
  const _WorkspaceSection({
    super.key,
    required this.machine,
    required this.workspace,
    required this.panes,
    required this.open,
    required this.showAll,
    required this.onToggle,
    required this.onShowAll,
  });

  final MachineConnection machine;
  final Workspace workspace;
  final List<PaneEntry> panes;
  final bool open;
  final bool showAll;
  final VoidCallback onToggle;
  final VoidCallback onShowAll;

  @override
  Widget build(BuildContext context) {
    final live = machine.isLive;
    final place = machine.places.ofWorkspace(workspace.id);

    // These are row descriptions only: [Collapse] builds nothing for a
    // workspace that is closed.
    final rows = machinePaneRows(
      machine: machine,
      entries: panes,
      showAll: showAll,
      onShowAll: onShowAll,
      folderOf: (pane) => placeName(machine.places, pane.cwd),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionLabel(
          label: workspace.label.isEmpty ? workspace.id : workspace.label,
          // The rows listed, not herdr's count: sessions placed under a
          // checkout elsewhere are not in this list.
          count: panes.length,
          expanded: open,
          onTap: onToggle,
          leading: StatusGlyph(status: workspace.status, size: IconSize.inline, dim: !live, blankIdle: true),
          // Nudged right so the dots line up with the chevrons of the rows below;
          // the hit box moves with them.
          trailing: Transform.translate(
            offset: const Offset(machineDotsNudge, 0),
            child: CircleButton(
              icon: LucideIcons.ellipsis,
              tooltip: 'Workspace actions',
              filled: false,
              size: CircleButton.compact,
              onPressed: live ? () => showWorkspaceActions(context, machine, workspace) : null,
            ),
          ),
        ),
        Collapse(
          open: open,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              RowColumn(rows: rows),
              if (place != null) ClosedWorktreesRow(machine: machine, repoKey: place.repoKey, repoName: place.repoName),
            ],
          ),
        ),
      ],
    );
  }
}
