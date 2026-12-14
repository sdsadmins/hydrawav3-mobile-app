import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/router/route_names.dart';
import '../../../../core/theme/hw_tokens.dart';
import '../../../../core/theme/widgets/hw_primitives.dart';
import '../../../clients/domain/client_model.dart';
import '../../../clients/presentation/providers/client_providers.dart';
import '../../../protocols/domain/protocol_model.dart';
import '../../../../core/utils/logger.dart';
import '../../domain/pending_session_outcome_model.dart';
import '../../domain/question_answer_model.dart';
import '../providers/pending_outcomes_provider.dart';

/// Post-session screen — UI handoff `#scr-ready-after` / `renderAfter` parity
/// (`hydrawav3-ui-handoff/app.js`:3908–3959).
///
/// Shown whenever a session completes or is stopped — from the live card, or
/// pushed by [SessionOutcomeGate] when the run ended while the user was on
/// another screen.
///
/// Asks EVERY question the admin configured on the protocols that ran, with
/// every preset answer as its own chip, plus practitioner remarks — the same
/// content as `showPostSessionOutcomesSheet`, which until now was the only place
/// that showed them. This screen used to render a single hardcoded YES / NO
/// "outcome pulse" built from the FIRST question of the FIRST protocol, so a
/// protocol with two questions only ever asked one, and any answer option that
/// wasn't recognisably a yes or a no was unreachable.
///
/// F-18: one check-in per person. When the same client's other sessions stopped
/// with this one, they share this screen and one answer is saved on all of them
/// (v7 `LB-records` `sitting`). Different people get their own.
///
/// The session is logged to history whichever way this screen is left — the
/// "Save & done" button is a shortcut, never a requirement. See
/// [PendingOutcomesNotifier.autoLog].
class SessionAfterScreen extends ConsumerStatefulWidget {
  final String sessionId;

  /// Optional overrides for a caller that already knows the run's shape. Both
  /// default to the queued snapshot, which is the only source available when the
  /// run ended off-screen.
  final bool? stoppedEarly;
  final int? remainingSeconds;

  const SessionAfterScreen({
    super.key,
    required this.sessionId,
    this.stoppedEarly,
    this.remainingSeconds,
  });

  @override
  ConsumerState<SessionAfterScreen> createState() => _SessionAfterScreenState();
}

class _SessionAfterScreenState extends ConsumerState<SessionAfterScreen> {
  /// Chosen preset answer, keyed `protocol::question`.
  final Map<String, String> _selected = {};

  /// Free-text answer for a question the admin left without preset options,
  /// keyed the same way.
  final Map<String, TextEditingController> _freeText = {};

  /// Practitioner remarks for the whole session.
  final TextEditingController _remarks = TextEditingController();

  bool _saving = false;

  /// v7 `40-recap` E8: a fresh headline each time a session finishes.
  static const _headlines = [
    'Nice work!',
    'Excellent!',
    'Well done!',
    'Amazing job!',
    'Fantastic!',
    'Way to go!',
    'Beautifully done!',
  ];
  late final String _headline =
      _headlines[math.Random().nextInt(_headlines.length)];

  /// True once the record has been handed to [PendingOutcomesNotifier] — stops
  /// [dispose] from logging it a second time.
  bool _logged = false;

  /// Sessions this one check-in covers, this screen's own first.
  late final Set<String> _ids;

  /// Sessions ending this close together are one sitting.
  static const _sameSitting = Duration(seconds: 60);

  /// Captured in [initState]: `ref` is no longer usable once dispose runs.
  late final PendingOutcomesNotifier _outcomes;

  static String _key(String protocol, String question) => '$protocol::$question';

  @override
  void initState() {
    super.initState();
    appLogger.i(
      '🩺 OUTCOME-DEBUG: SessionAfterScreen.initState — sessionId=${widget.sessionId}, '
      'pendingExists=${ref.read(pendingOutcomesProvider.notifier).getById(widget.sessionId) != null}',
    );
    _outcomes = ref.read(pendingOutcomesProvider.notifier);
    _ids = {widget.sessionId};
    // Hold back the automatic save while the user is answering, so their
    // answers still ride along on the single `/intake` POST.
    _outcomes.markUnderReview(widget.sessionId);
    _join();
    // With Stop all the person's other sessions end a moment after this one.
    ref.listenManual(pendingOutcomesProvider, (_, __) {
      if (!_logged && mounted && _join()) setState(() {});
    });
  }

  /// Adds the same person's sessions that stopped together with this one.
  /// True when one was added.
  bool _join() {
    final first = _pending;
    final who = first?.clientId;
    if (first == null || who == null) return false;
    var added = false;
    for (final e in ref.read(pendingOutcomesProvider)) {
      if (e.answers != null ||
          e.clientId != who ||
          e.stoppedEarly != first.stoppedEarly ||
          e.createdAt.difference(first.createdAt).abs() > _sameSitting) {
        continue;
      }
      if (!_ids.add(e.sessionId)) continue;
      _outcomes.markUnderReview(e.sessionId);
      added = true;
    }
    return added;
  }

  @override
  void dispose() {
    appLogger.i(
      '🩺 OUTCOME-DEBUG: SessionAfterScreen.dispose — sessionId=${widget.sessionId}, '
      'logged=$_logged',
    );
    // Left by ANY route — back gesture, nav tab, system back — still logs the
    // session, with whatever was answered.
    if (!_logged) {
      _logged = true;
      for (final e in _entries) {
        unawaited(_outcomes.autoLog(
          e.sessionId,
          outcomes: _collectOutcomes(e),
          force: true,
        ));
      }
    }
    _ids.forEach(_outcomes.clearUnderReview);
    for (final c in _freeText.values) {
      c.dispose();
    }
    _remarks.dispose();
    super.dispose();
  }

  PendingSessionOutcome? get _pending => _outcomes.getById(widget.sessionId);

  /// Every session this check-in covers that is still queued.
  List<PendingSessionOutcome> get _entries =>
      _ids.map(_outcomes.getById).whereType<PendingSessionOutcome>().toList();

  /// Every protocol that ran, with the questions to ask. Plus runs list one
  /// section per sub-protocol. Across sessions the same question is asked once.
  List<_Section> get _sections {
    final entries = _entries;
    final out = <_Section>[];
    final asked = <String>{};
    for (final e in entries) {
      final mine = <String>{};
      for (final section in e.sheetProtocolQuestions) {
        final questions = [
          for (final q in section.questions)
            if (!asked.contains(_same(q))) q,
        ];
        mine.addAll(section.questions.map(_same));
        if (questions.isNotEmpty &&
            !out.any((o) => o.protocolName == section.protocolName)) {
          out.add((protocolName: section.protocolName, questions: questions));
        }
      }
      asked.addAll(mine);
    }
    return out;
  }

  /// Two questions are the same when the words and the answers are.
  static String _same(ProtocolQuestion q) => [
        q.text.trim().toLowerCase(),
        for (final a in q.answers) a.answer.trim().toLowerCase(),
      ].join('|');

  TextEditingController _controller(String key) =>
      _freeText.putIfAbsent(key, TextEditingController.new);

  /// What was answered under [key], with its question's own kind of input.
  String _answerAt(String protocol, ProtocolQuestion q) {
    final k = _key(protocol, q.text);
    return q.answers.isNotEmpty
        ? (_selected[k] ?? '')
        : (_freeText[k]?.text.trim() ?? '');
  }

  /// The answer for one session's question: its own, or the one given to the
  /// same question under another session of this sitting.
  String _answerFor(String protocol, ProtocolQuestion q, List<_Section> shown) {
    final own = _answerAt(protocol, q);
    if (own.isNotEmpty) return own;
    if (shown.any((s) =>
        s.protocolName == protocol &&
        s.questions.any((x) => _same(x) == _same(q)))) {
      return '';
    }
    for (final s in shown) {
      for (final x in s.questions) {
        if (_same(x) == _same(q)) return _answerAt(s.protocolName, x);
      }
    }
    return '';
  }

  /// Snapshot wins; the constructor args only override it for a caller that has
  /// fresher engine state.
  bool get _stoppedEarly =>
      widget.stoppedEarly ?? (_pending?.stoppedEarly ?? false);

  String _playerLabel(PendingSessionOutcome? pending) {
    if (pending?.clientId == null) return 'Guest';
    final clients = ref.read(clientListProvider).valueOrNull ?? const <Client>[];
    for (final c in clients) {
      if (c.id == pending!.clientId) return c.displayName;
    }
    return 'Client';
  }

  String _sessionSubtitle(PendingSessionOutcome? pending) {
    final who = _playerLabel(pending);
    final entries = _entries;
    final names = {for (final e in entries) e.protocolName};
    final proto = names.isEmpty
        ? (pending?.protocolName ?? 'Session')
        : names.join(', ');
    final units = {for (final e in entries) ...e.deviceIds}.length;
    return units > 1 ? '$who · $proto · on $units units' : '$who · $proto';
  }

  /// How long the run actually lasted, or 0 when that isn't known.
  int get _elapsedSeconds {
    final pending = _pending;
    if (pending == null) return 0;
    final override = widget.remainingSeconds;
    return override == null
        ? _entries.fold(
            pending.elapsedSeconds, (m, e) => math.max(m, e.elapsedSeconds))
        : math.max(0, pending.totalDurationSeconds - override);
  }

  static String _ranFor(int sec) => '${sec ~/ 60}m ${sec % 60}s';

  /// Collect what has been answered so far — mirrors `_collect` in
  /// `post_session_outcomes_sheet.dart`, including the preset's rank (web
  /// parity: `matched?.rank || 0`; free text has no preset, so 0).
  PostSessionOutcomes _collectOutcomes(PendingSessionOutcome entry) {
    final byProtocol = <String, List<QuestionAnswer>>{};
    // A partial session records no outcome (see the stopped-early copy below),
    // but remarks are still worth keeping.
    if (!_stoppedEarly) {
      final shown = _sections;
      for (final section in entry.sheetProtocolQuestions) {
        final answers = <QuestionAnswer>[];
        for (final q in section.questions) {
          final answer = _answerFor(section.protocolName, q, shown);
          if (answer.isEmpty) continue;
          answers.add(QuestionAnswer(
            question: q.text,
            answer: answer,
            rank: q.rankForAnswer(answer) ?? 0,
          ));
        }
        if (answers.isNotEmpty) byProtocol[section.protocolName] = answers;
      }
    }
    final notes = _remarks.text.trim();
    return PostSessionOutcomes(
      answersByProtocol: byProtocol,
      discomfortAfterByArea: const {},
      notes: notes.isEmpty ? null : notes,
    );
  }

  /// How many questions are still unanswered — drives the button's copy so
  /// "Save & done" never quietly discards a half-filled form.
  int get _unanswered {
    if (_stoppedEarly) return 0;
    var n = 0;
    for (final section in _sections) {
      for (final q in section.questions) {
        if (_answerAt(section.protocolName, q).isEmpty) n++;
      }
    }
    return n;
  }

  Future<void> _finish() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final entries = _entries;
      if (entries.isNotEmpty) {
        // Collected first: finalizing drops each entry from the queue.
        final answers = [
          for (final e in entries) (id: e.sessionId, got: _collectOutcomes(e)),
        ];
        _logged = true;
        _ids.forEach(_outcomes.clearUnderReview);
        await Future.wait(
            [for (final a in answers) _outcomes.finalize(a.id, a.got)]);
      }
      if (!mounted) return;
      context.go(RoutePaths.home);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    final pending = _pending;
    final stoppedEarly = _stoppedEarly;
    final sections = _sections;
    final showQuestions = !stoppedEarly && sections.isNotEmpty;
    final ran = _elapsedSeconds;
    final who = _playerLabel(pending);

    final totalQuestions = sections.fold<int>(
      0,
      (sum, s) => sum + s.questions.length,
    );

    return Scaffold(
      backgroundColor: p.bg,
      body: SafeArea(
        child: ListView(
          padding: EdgeInsets.fromLTRB(
            HwSpace.s4,
            0,
            HwSpace.s4,
            HwSpace.s4 + MediaQuery.of(context).viewInsets.bottom,
          ),
          children: [
            const SizedBox(height: 22),
            _recapCard(p, pending, stoppedEarly, showQuestions, ran),
            if (showQuestions) ...[
              const SizedBox(height: HwSpace.s3),
              Row(
                children: [
                  Expanded(
                    child: HwEyebrow(totalQuestions == 1
                        ? 'One quick check · ${who.split(' ').first}'
                        : 'Quick check · ${who.split(' ').first}'),
                  ),
                  Text(
                    '$totalQuestions question${totalQuestions == 1 ? '' : 's'}',
                    style: TextStyle(fontSize: HwType.cap, color: p.ink3),
                  ),
                ],
              ),
              const SizedBox(height: HwSpace.s2),
              for (final section in sections) ...[
                _protocolSection(p, section),
                const SizedBox(height: HwSpace.s2),
              ],
              Text(
                _unanswered == totalQuestions
                    ? 'Answers are saved with this session when you tap Done.'
                    : 'Noted, thanks for the check-in.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: p.ink3),
              ),
            ],
            const SizedBox(height: HwSpace.s2),
            const HwEyebrow('Remarks'),
            const SizedBox(height: HwSpace.s2),
            HwCard(
              child: _field(
                p,
                _remarks,
                hint: 'Practitioner notes (optional)…',
                maxLines: 3,
              ),
            ),
            const SizedBox(height: HwSpace.s3),
            _RecapDone(
              label: !stoppedEarly &&
                      _unanswered > 0 &&
                      _unanswered < totalQuestions
                  ? 'Done ($_unanswered left)'
                  : 'Done',
              busy: _saving,
              onTap: _finish,
            ),
          ],
        ),
      ),
    );
  }

  /// v7 `.v5r-card`: who and what ran, the badge, the headline and how long it
  /// ran. No readiness bars or points (F-20).
  Widget _recapCard(RefPalette p, PendingSessionOutcome? pending,
      bool stoppedEarly, bool showQuestions, int ran) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    const copper = Color(0xFFB27D5C);
    const amber = Color(0xFFF59E0B);
    final tone = stoppedEarly ? amber : copper;
    final body = TextStyle(fontSize: 13, height: 1.5, color: p.ink2);
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: p.card,
        borderRadius: BorderRadius.circular(32),
        border: Border.all(
            color: const Color.fromRGBO(192, 157, 132, .35), width: 1.5),
        boxShadow: p.shadow,
      ),
      child: Stack(
        children: [
          if (!stoppedEarly)
            const Positioned.fill(child: IgnorePointer(child: _RecapBurst())),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 26, 20, 22),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 34),
                  child: Text(
                    _sessionSubtitle(pending),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      letterSpacing: .72,
                      color: p.ink3,
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Center(
                  child: _SpringIn(
                    child: Container(
                      width: 80,
                      height: 80,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: RadialGradient(colors: [
                          tone.withValues(alpha: .38),
                          tone.withValues(alpha: .08),
                        ]),
                        boxShadow: [
                          BoxShadow(
                              color: tone.withValues(alpha: .25),
                              blurRadius: 30),
                        ],
                      ),
                      child: Icon(
                        stoppedEarly
                            ? Icons.stop_rounded
                            : Icons.check_circle_outline_rounded,
                        size: stoppedEarly ? 40 : 36,
                        color: tone,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  stoppedEarly ? 'Stopped early.' : _headline,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: 'Georgia',
                    fontFamilyFallback: const ['Times New Roman', 'serif'],
                    fontSize: 32,
                    height: 1.2,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -.32,
                    color: dark ? Colors.white : const Color(0xFF3A2E24),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  ran > 0
                      ? '${_ranFor(ran)} of recovery logged.'
                      : 'Session logged.',
                  textAlign: TextAlign.center,
                  style: body,
                ),
                if (stoppedEarly) ...[
                  const SizedBox(height: 6),
                  Text(
                    'No outcome is recorded for a session stopped early.',
                    textAlign: TextAlign.center,
                    style: body.copyWith(color: p.ink3),
                  ),
                ] else ...[
                  const SizedBox(height: 6),
                  const Text(
                    'See you again tomorrow.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: copper),
                  ),
                  if (!showQuestions && pending?.clientId == null) ...[
                    const SizedBox(height: 6),
                    Text(
                      'Guest session logged, tag a player next time to build '
                      'their history.',
                      textAlign: TextAlign.center,
                      style: body.copyWith(color: p.ink3),
                    ),
                  ],
                ],
              ],
            ),
          ),
          Positioned(
            top: 6,
            right: 6,
            child: Semantics(
              button: true,
              container: true,
              label: 'Close, save the session and return',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _finish,
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: p.card,
                      border: Border.all(color: p.cardline),
                    ),
                    child: Icon(Icons.close_rounded, size: 16, color: p.ink2),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// One protocol's block: its name, then every question numbered, each with all
  /// of its configured answers as chips (or a text field when the admin defined
  /// no presets).
  Widget _protocolSection(
    RefPalette p,
    ({String protocolName, List<ProtocolQuestion> questions}) section,
  ) {
    return HwCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: p.copper,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  section.protocolName,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: p.ink,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: HwSpace.s2),
          for (var i = 0; i < section.questions.length; i++) ...[
            if (i > 0) const SizedBox(height: HwSpace.s3),
            Text(
              '${i + 1}. ${section.questions[i].text}',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                height: 1.35,
                color: p.ink2,
              ),
            ),
            const SizedBox(height: HwSpace.s2),
            if (_isYesNo(section.questions[i]))
              _yesNo(p, section.protocolName, section.questions[i])
            else if (section.questions[i].answers.isNotEmpty)
              _answerChips(p, section.protocolName, section.questions[i])
            else
              _field(
                p,
                _controller(
                    _key(section.protocolName, section.questions[i].text)),
                hint: 'Enter the client’s response…',
              ),
          ],
        ],
      ),
    );
  }

  static bool _isYesNo(ProtocolQuestion q) =>
      q.answers.length == 2 &&
      q.answers.map((a) => a.answer.trim().toLowerCase()).toSet().containsAll(
          const {'yes', 'no'});

  /// v7 `.v5r-yn`: a plain Yes / No question gets the two big buttons, in the
  /// admin's own order.
  Widget _yesNo(RefPalette p, String protocolName, ProtocolQuestion q) {
    final k = _key(protocolName, q.text);
    const green = Color(0xFF3F8E6E);
    const slate = Color(0xFF46545E);
    return Row(
      children: [
        for (var i = 0; i < q.answers.length; i++) ...[
          if (i > 0) const SizedBox(width: 10),
          Expanded(
            child: () {
              final answer = q.answers[i].answer;
              final yes = answer.trim().toLowerCase() == 'yes';
              final on = _selected[k] == answer;
              final fg = on ? Colors.white : (yes ? green : p.ink2);
              return Semantics(
                button: true,
                container: true,
                selected: on,
                child: HwPress(
                  onTap: () => setState(() {
                    if (on) {
                      _selected.remove(k);
                    } else {
                      _selected[k] = answer;
                    }
                  }),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    decoration: BoxDecoration(
                      color: on
                          ? (yes ? green : slate)
                          : (yes ? green.withValues(alpha: .06) : p.chipBg),
                      borderRadius: BorderRadius.circular(22),
                      border: Border.all(
                        width: 2,
                        color: on
                            ? (yes ? green : slate)
                            : (yes ? green.withValues(alpha: .3) : p.cardline),
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(yes ? Icons.check_rounded : Icons.close_rounded,
                            size: 17, color: fg),
                        const SizedBox(width: 7),
                        Text(
                          answer,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                            color: fg,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }(),
          ),
        ],
      ],
    );
  }

  /// Every configured answer, in the admin's own order — no yes/no guessing.
  Widget _answerChips(RefPalette p, String protocolName, ProtocolQuestion q) {
    final k = _key(protocolName, q.text);
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final option in q.answers)
          () {
            final sel = _selected[k] == option.answer;
            return Material(
              color: sel ? p.copper.withValues(alpha: 0.16) : p.chipBg,
              borderRadius: BorderRadius.circular(999),
              child: InkWell(
                borderRadius: BorderRadius.circular(999),
                // Tapping the chosen chip again clears it, so a mis-tap doesn't
                // lock an answer in.
                onTap: () => setState(() {
                  if (sel) {
                    _selected.remove(k);
                  } else {
                    _selected[k] = option.answer;
                  }
                }),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: sel ? p.copper : p.cardline),
                  ),
                  child: Text(
                    option.answer,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: sel ? p.copperInk : p.ink2,
                    ),
                  ),
                ),
              ),
            );
          }(),
      ],
    );
  }

  Widget _field(
    RefPalette p,
    TextEditingController controller, {
    required String hint,
    int maxLines = 1,
  }) {
    return TextField(
      controller: controller,
      maxLines: maxLines,
      style: TextStyle(color: p.ink, fontSize: 14),
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: TextStyle(color: p.ink3),
        filled: true,
        fillColor: p.chipBg,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: p.cardline),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: p.cardline),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: p.copper),
        ),
      ),
    );
  }
}

typedef _Section = ({
  String protocolName,
  List<ProtocolQuestion> questions
});

/// v7 `.v5r-done`: the copper Done button.
class _RecapDone extends StatelessWidget {
  final String label;
  final bool busy;
  final VoidCallback onTap;
  const _RecapDone({
    required this.label,
    required this.busy,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    const ink = Color(0xFF2B1D12);
    return Semantics(
      button: true,
      container: true,
      child: HwPress(
        onTap: busy ? () {} : onTap,
        child: Container(
          padding: const EdgeInsets.all(15),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(22),
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFFDEB393), Color(0xFFB27D5C)],
            ),
            boxShadow: const [
              BoxShadow(
                color: Color.fromRGBO(169, 130, 95, .5),
                blurRadius: 20,
                spreadRadius: -8,
                offset: Offset(0, 8),
              ),
            ],
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: busy
                ? const [
                    SizedBox(
                      width: 18,
                      height: 18,
                      child:
                          CircularProgressIndicator(strokeWidth: 2, color: ink),
                    ),
                  ]
                : [
                    Text(
                      label.toUpperCase(),
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.3,
                        color: ink,
                      ),
                    ),
                    const SizedBox(width: 8),
                    const Icon(Icons.arrow_forward_rounded,
                        size: 16, color: ink),
                  ],
          ),
        ),
      ),
    );
  }
}

/// The badge springs in (`v5rBadge`).
class _SpringIn extends StatelessWidget {
  final Widget child;
  const _SpringIn({required this.child});

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 700),
      curve: const Cubic(.34, 1.56, .64, 1),
      builder: (context, t, child) => Transform.rotate(
        angle: -20 * math.pi / 180 * (1 - t),
        child: Transform.scale(scale: math.max(0, t), child: child),
      ),
      child: child,
    );
  }
}

/// The copper sparks behind a finished session's badge (`.v5r-burst`), once.
class _RecapBurst extends StatelessWidget {
  const _RecapBurst();

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      return const SizedBox.shrink();
    }
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 1100),
      builder: (context, t, _) => CustomPaint(painter: _BurstPainter(t)),
    );
  }
}

class _BurstPainter extends CustomPainter {
  final double t;
  _BurstPainter(this.t);

  static const _colors = [
    Color(0xFFC69E83),
    Color(0xFFB27D5C),
    Color(0xFFE4BE97),
    Color(0xFFF2CFA0),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    if (t >= 1) return;
    final c = Offset(size.width / 2, 106);
    final out = Curves.easeOutCubic.transform(t);
    final fade = 1 - t;
    canvas.drawCircle(
      c,
      40 + 80 * out,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..color = const Color(0xFFC9A788).withValues(alpha: .6 * fade),
    );
    for (var i = 0; i < 20; i++) {
      final a = i / 20 * 2 * math.pi;
      final d = (90 + (i * 37 % 120)) * out;
      canvas.drawCircle(
        c + Offset(math.cos(a), math.sin(a)) * d,
        3 * (1 - .8 * t),
        Paint()..color = _colors[i % 4].withValues(alpha: fade),
      );
    }
  }

  @override
  bool shouldRepaint(_BurstPainter old) => old.t != t;
}
