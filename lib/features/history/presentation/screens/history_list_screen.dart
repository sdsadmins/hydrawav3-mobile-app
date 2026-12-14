import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/router/route_names.dart';
import '../../../../core/theme/hw_tokens.dart';
import '../../../../core/theme/widgets/hw_icon.dart';
import '../../../../core/theme/widgets/hw_primitives.dart';
import '../../../clients/domain/client_model.dart';
import '../../../clients/presentation/providers/client_providers.dart';
import '../../data/history_repository.dart';
import '../../domain/session_history_model.dart';
import '../../../session/domain/pending_session_outcome_model.dart';
import '../../../session/presentation/providers/pending_outcomes_provider.dart';
import '../../../session/presentation/widgets/post_session_outcomes_sheet.dart';

/// The "Guest" chip's id: sessions run with no client picked.
const _kGuest = '__guest__';

/// One chip's rows: a client's own list, or Guest's from the full list.
final _rowsProvider = Provider.autoDispose
    .family<AsyncValue<List<SessionHistoryItem>>, String>((ref, id) {
  if (id != _kGuest) return ref.watch(clientHistoryProvider(id));
  return ref.watch(allSessionsProvider).whenData((all) => [
        for (final s in all)
          if (s.isGuest) s
      ]);
});

/// Session history — ported from the UI spec's `renderHistory()` (app.js:2656).
///
/// Rows group under day headers, and each carries the outcome-check result
/// rather than a raw duration. Everything comes from `GET /intake/all`.
class HistoryListScreen extends ConsumerStatefulWidget {
  /// Rendered as a tab inside the Users screen rather than as its own page:
  /// drops the Scaffold, the backbar and the segmented control (the host page
  /// already provides that context) and keeps the filter + list.
  final bool embedded;

  /// Open on Guest's sessions (the Guest row on the Clients tab).
  final bool guest;

  const HistoryListScreen(
      {super.key, this.embedded = false, this.guest = false});

  @override
  ConsumerState<HistoryListScreen> createState() => _HistoryListScreenState();
}

class _HistoryListScreenState extends ConsumerState<HistoryListScreen> {
  /// Null = the "All" chip; otherwise a client id.
  late String? _clientId = widget.guest ? _kGuest : null;
  bool _outcomesSheetOpen = false;
  final _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Retry any answered-but-unsynced outcome POSTs (best-effort).
      ref.read(pendingOutcomesProvider.notifier).drainSyncPending();
    });
    // Fire loadMore a bit before the physical bottom so the next page is
    // usually ready before the user actually reaches the end of the list.
    _scrollController.addListener(() {
      if (!_scrollController.hasClients) return;
      // A specific client's history arrives complete in one call — nothing
      // to page through, so scroll-triggered loading only applies to "All".
      if (_clientId != null) return;
      final position = _scrollController.position;
      if (position.pixels >= position.maxScrollExtent - 300) {
        ref.read(historyPagingProvider.notifier).loadMore();
      }
    });
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);

    // Sessions still awaiting a post-session review (unanswered only), pinned
    // above the history. No auto-prompt — the sheet opens on tap.
    final pendingReviews = ref
        .watch(pendingOutcomesProvider)
        .where((e) => e.answers == null)
        .toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

    final pageState = ref.watch(historyPagingProvider);
    final clients = ref.watch(clientListProvider).valueOrNull ?? const [];

    // "All" chip: the scroll-paginated org-wide list. A specific client chip:
    // that client's own endpoint (GET /intake/client/:clientId) — fast (one
    // client's sessions, not the whole org) and complete on the first call,
    // so it must NOT be answered by filtering whatever's currently loaded
    // from the "All" pages, which used to silently show nothing for a client
    // whose sessions hadn't been scrolled into view yet.
    final isAllMode = _clientId == null;
    final clientAsync =
        isAllMode ? null : ref.watch(_rowsProvider(_clientId!));

    final rows =
        isAllMode ? pageState.items : (clientAsync!.valueOrNull ?? const []);
    final rowsLoading =
        isAllMode ? pageState.isLoading : (clientAsync!.isLoading);
    final rowsError = isAllMode ? pageState.error : clientAsync!.error;

    final filtered = [...rows]..sort((a, b) {
        final ad = a.createdAt;
        final bd = b.createdAt;
        if (ad == null && bd == null) return 0;
        if (ad == null) return 1; // unknown dates sink
        if (bd == null) return -1;
        return bd.compareTo(ad);
      });

    // The whole roster from [clientListProvider], not filtered to "clients
    // who already have history" — that used to require [allSessionsProvider]
    // (the full org-wide session list) to load first, which is the slow,
    // multi-page fetch. clientListProvider is a single fast org-scoped call,
    // so the chip row now renders immediately regardless of session-list
    // load time. A client with no sessions yet just shows "No sessions yet"
    // when tapped, which is a fine, honest state.
    final chipClients = [...clients]
      ..sort((a, b) => a.displayName.compareTo(b.displayName));

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!widget.embedded) ...[
          HwBackBar(
            title: 'History',
            subtitle: '${filtered.length} session'
                '${filtered.length == 1 ? '' : 's'} · outcome checks build '
                'the story',
          ),
          const SizedBox(height: HwSpace.s2),
          HwSegmented(
            labels: const ['Clients', 'History'],
            selectedIndex: 1,
            onSelected: (i) {
              if (i == 0) context.go(RoutePaths.users);
            },
          ),
          const SizedBox(height: HwSpace.s3),
        ],
        if (filtered.isNotEmpty && widget.embedded) ...[
          Padding(
            padding: const EdgeInsets.only(left: 2),
            child: Text(
              // While more pages wait below, the total is not known yet.
              '${filtered.length}${isAllMode && pageState.hasMore ? '+' : ''} '
              'session${filtered.length == 1 ? '' : 's'} · newest first',
              style: TextStyle(fontSize: 12.5, color: p.ink3),
            ),
          ),
          const SizedBox(height: 12),
        ],
        if (chipClients.isNotEmpty) ...[
          HwChipRow(
            labels: [
              'All',
              'Guest',
              // Full name, not just the first word — two clients sharing a
              // first name were indistinguishable in the filter row.
              for (final c in chipClients) c.displayName,
            ],
            selectedIndex: _clientId == null
                ? 0
                : _clientId == _kGuest
                    ? 1
                    : chipClients.indexWhere((c) => c.id == _clientId) + 2,
            onSelected: (i) => setState(() {
              _clientId = i == 0
                  ? null
                  : i == 1
                      ? _kGuest
                      : chipClients[i - 2].id;
            }),
          ),
          const SizedBox(height: HwSpace.s2),
        ],
        Expanded(
          child: RefreshIndicator(
            color: p.copper,
            backgroundColor: p.card,
            onRefresh: () => isAllMode
                ? ref.read(historyPagingProvider.notifier).refresh()
                : _clientId == _kGuest
                    ? ref.refresh(allSessionsProvider.future)
                    : ref.refresh(clientHistoryProvider(_clientId!).future),
            child: ListView(
              controller: _scrollController,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.only(bottom: widget.embedded ? 16 : 108),
              children: [
                for (final entry in pendingReviews)
                  Padding(
                    padding: const EdgeInsets.only(bottom: HwSpace.s2),
                    child: _NeedsReviewCard(
                      entry: entry,
                      onTap: () => _reviewOutcomes(entry),
                    ),
                  ),
                if (rowsLoading && rows.isEmpty)
                  const _HistorySkeleton()
                else if (rowsError != null && rows.isEmpty)
                  _Message(
                    "Couldn't load history.",
                    onRetry: () => isAllMode
                        ? ref
                            .read(historyPagingProvider.notifier)
                            .loadFirstPage()
                        : _clientId == _kGuest
                            ? ref.invalidate(allSessionsProvider)
                            : ref.invalidate(
                                clientHistoryProvider(_clientId!)),
                  )
                else if (filtered.isEmpty)
                  const _Message(
                    'No sessions yet. Completed sessions land here.',
                  )
                else ...[
                  _SessionList(sessions: filtered, clients: clients),
                  // Bottom-of-list state — "All" mode only: a spinner while
                  // the next page loads, or a small inline retry if the last
                  // loadMore() failed (existing rows stay on screen either
                  // way). A single client's history arrives complete in one
                  // call, so there's no "more" to page through here.
                  if (isAllMode && pageState.isLoadingMore)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: HwSpace.s3),
                      child: Center(
                        child: SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      ),
                    )
                  else if (isAllMode &&
                      pageState.error != null &&
                      rows.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: HwSpace.s2),
                      child: Center(
                        child: TextButton(
                          onPressed: () => ref
                              .read(historyPagingProvider.notifier)
                              .loadMore(),
                          child:
                              const Text('Couldn\'t load more, tap to retry'),
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      ],
    );

    if (widget.embedded) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18),
        child: content,
      );
    }

    return Scaffold(
      backgroundColor: p.bg,
      body: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18),
          child: content,
        ),
      ),
    );
  }

  /// Show the outcomes sheet for [entry], then finalize (single `/intake` POST
  /// with answers, or a bare log on Skip/dismiss).
  Future<void> _reviewOutcomes(PendingSessionOutcome entry) async {
    if (_outcomesSheetOpen) return;
    _outcomesSheetOpen = true;
    try {
      final outcomes = await showPostSessionOutcomesSheet(
        context,
        pendingOutcome: entry,
      );
      await ref
          .read(pendingOutcomesProvider.notifier)
          .finalize(entry.sessionId, outcomes);
    } finally {
      _outcomesSheetOpen = false;
    }
  }
}

// ---------------------------------------------------------------------------

/// The whole list lives in one card, with day headers injected between rows
/// whenever the date changes.
class _SessionList extends StatelessWidget {
  final List<SessionHistoryItem> sessions;
  final List<Client> clients;

  const _SessionList({required this.sessions, required this.clients});

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    final rows = <Widget>[];
    String? lastDay;

    for (var i = 0; i < sessions.length; i++) {
      final s = sessions[i];
      final day = _dayKey(s.createdAt);
      if (day != lastDay) {
        rows.add(Padding(
          padding: EdgeInsets.fromLTRB(0, rows.isEmpty ? 6 : 12, 0, 4),
          child: HwEyebrow(_dayLabel(s.createdAt)),
        ));
        lastDay = day;
      } else if (rows.isNotEmpty) {
        rows.add(Divider(height: 1, color: p.divider));
      }
      rows.add(_SessionRow(session: s, clients: clients));
    }

    return HwCard(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch, children: rows),
    );
  }

  static String _dayKey(DateTime? at) {
    if (at == null) return 'unknown';
    final l = at.toLocal();
    return '${l.year}-${l.month}-${l.day}';
  }

  static String _dayLabel(DateTime? at) =>
      at == null ? 'Undated' : dayLabel(at);
}

class _SessionRow extends StatelessWidget {
  final SessionHistoryItem session;
  final List<Client> clients;

  const _SessionRow({required this.session, required this.clients});

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    final name = session.isGuest
        ? 'Guest'
        : clients
                .where((c) => c.id == session.clientId)
                .map((c) => c.displayName)
                .firstOrNull ??
            'Client';

    return HwPress(
      onTap: () => context.push('/history/${session.id}', extra: session),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 13),
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: p.card2,
                shape: BoxShape.circle,
                border: Border.all(color: p.line, width: 1.5),
              ),
              child: Text(
                _initials(name),
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  color: p.ink2,
                ),
              ),
            ),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: p.ink,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    _label(session),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style:
                        TextStyle(fontSize: 12.5, height: 1.3, color: p.ink2),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            CheckInPill(session),
          ],
        ),
      ),
    );
  }

  /// v7: "Protocol · 2:35 pm" (duration and unit are in the detail).
  static String _label(SessionHistoryItem s) {
    final protocol = s.protocols.isEmpty
        ? 'Session'
        : (s.protocols.first.protocol ?? 'Session');
    return [
      if (s.isSessionCoach) 'Session Coach',
      if (protocol.isNotEmpty) protocol,
      if (s.createdAt != null) clockLabel(s.createdAt!),
    ].join(' · ');
  }

  static String _initials(String name) {
    final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty);
    if (parts.isEmpty) return '–';
    if (parts.length == 1) return parts.first.characters.first.toUpperCase();
    return (parts.first.characters.first + parts.last.characters.first)
        .toUpperCase();
  }
}

/// v7's trailing status: "Check-in · yes / no", or a dash when the client was
/// never asked or skipped it.
class CheckInPill extends StatelessWidget {
  final SessionHistoryItem session;
  const CheckInPill(this.session, {super.key});

  @override
  Widget build(BuildContext context) => switch (session.checkIn) {
        true => const HwPill('Check-in · yes', tone: HwPillTone.good),
        false => const HwPill('Check-in · no', tone: HwPillTone.low),
        null => Text('—',
            style: TextStyle(
                fontSize: HwType.sm, color: RefPalette.of(context).ink3)),
      };
}

// ---------------------------------------------------------------------------

class _NeedsReviewCard extends StatelessWidget {
  final PendingSessionOutcome entry;
  final VoidCallback onTap;

  const _NeedsReviewCard({required this.entry, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    return HwCard(
      accented: true,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      child: HwRow(
        leading: HwIcon(HwIcons.chat, size: 19, color: p.copperInk),
        title: 'Session needs a quick check',
        subtitle: 'One check, builds your proof board',
        trailing: HwIcon(HwIcons.chev, size: 18, color: p.ink3),
        onTap: onTap,
      ),
    );
  }
}

class _Message extends StatelessWidget {
  final String text;
  final VoidCallback? onRetry;
  const _Message(this.text, {this.onRetry});

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 40),
      child: Column(
        children: [
          Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: HwType.sm, height: 1.5, color: p.ink2),
          ),
          if (onRetry != null) ...[
            const SizedBox(height: HwSpace.s3),
            HwPress(
              onTap: onRetry!,
              child: Text(
                'Retry',
                style: TextStyle(
                  fontSize: HwType.sm,
                  fontWeight: FontWeight.w700,
                  color: p.copperInk,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _HistorySkeleton extends StatelessWidget {
  const _HistorySkeleton();

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    return Column(
      children: [
        for (var i = 0; i < 6; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: HwSpace.s2),
            child: Container(
              height: 68,
              decoration: BoxDecoration(
                color: p.card,
                borderRadius: BorderRadius.circular(HwRadius.lg),
                border: Border.all(color: p.cardline),
              ),
            ),
          ),
      ],
    );
  }
}
