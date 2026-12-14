import '../../clients/domain/client_model.dart';

/// What a typed question is about, when the app can answer it by itself from
/// what it already has (v7.3 KZ-assist `tryAnswer`). Anything else goes to the
/// assistant on the server, exactly as before.
enum AskKind {
  /// "What did I run for Malik last time?"
  lastSession,

  /// "Who still needs a session today?"
  whoNeeds,

  /// "Does Malik still need a session today?"
  oneNeeds,

  /// "Where do I place the pads for lower back?"
  pads,

  /// "How do I use the app?"
  tour,
}

class AssistantAsk {
  final AskKind kind;

  /// The client named in the question, if any.
  final Client? client;
  const AssistantAsk(this.kind, [this.client]);
}

final _tour = RegExp(
    r'\b(tour|tutorial|walk ?through|show me around|how (do|does) (i|you|this) (use|work)( the| this)? app|how to use (the|this) app|getting started)\b');
final _last = RegExp(
    r'\b(last time|last session|previous session|what did (i|we) (run|do|use)|load .*session)\b');
final _one = RegExp(r'\b(still )?needs? a session\b|\bhad a session\b');
final _oneStart = RegExp(r'^(does|did|has|is)\b');
final _who = RegExp(
    r"\bwho (still )?needs?\b|\bneeds? a session\b|\bwho (hasn't|has not|hasnt)\b|\bstill to (go|do)\b|\bnot had a session\b");
final _pads = RegExp(r'\bpads?\b|\bplace\b|\bplacement\b');

/// Words that must reach the server: it asks its safety questions before it
/// shows any placement, and a local answer would skip them.
final _safety = RegExp(
    r'\b(pain\w*|hurts?|hurting|numb\w*|tingl\w*|weak\w*|pregnan\w*|pacemaker|implant\w*|surger\w*|surgical|operat\w*|injur\w*|fractur\w*|broken|torn|tear|swell\w*|swollen|cancer|tumou?r|blood|clots?|dvt|seizure\w*|epilep\w*|heart|cardiac|stent|infect\w*|wounds?|rash|sharp|shooting|radiat\w*|bladder|bowel|diabet\w*|neuropath\w*|stroke|sprain\w*|strain\w*)\b');

/// Reads [text]; null when it is not one of these questions.
AssistantAsk? readAsk(String text, List<Client> clients) {
  final s = text.trim().toLowerCase().replaceAll('’', "'");
  if (s.isEmpty) return null;
  if (_tour.hasMatch(s)) return const AssistantAsk(AskKind.tour);
  final named = clientNamedIn(s, clients);
  if (_last.hasMatch(s)) return AssistantAsk(AskKind.lastSession, named);
  if (named != null && _one.hasMatch(s) && _oneStart.hasMatch(s)) {
    return AssistantAsk(AskKind.oneNeeds, named);
  }
  if (_who.hasMatch(s)) return const AssistantAsk(AskKind.whoNeeds);
  if (_pads.hasMatch(s) &&
      !_safety.hasMatch(s) &&
      padAreaPatternIn(s) != null) {
    return const AssistantAsk(AskKind.pads);
  }
  return null;
}

/// The client whose full name, or longest single name, is in [lower].
Client? clientNamedIn(String lower, List<Client> clients) {
  Client? hit;
  var best = 0;
  final words = lower
      .replaceAll(RegExp("'s\\b"), '')
      .split(RegExp(r'[^\p{L}\p{N}]+', unicode: true))
      .toSet();
  for (final c in clients) {
    for (final name in {c.displayName, c.clientName}) {
      final full = name.trim().toLowerCase().replaceAll('’', "'");
      // a three-letter full name or longer, so a nickname like "Al" does not
      // match inside another word
      if (full.length > 2 && full.contains(' ') && lower.contains(full)) {
        if (full.length > best) {
          hit = c;
          best = full.length;
        }
        continue;
      }
      for (final w
          in full.split(RegExp(r'[^\p{L}\p{N}]+', unicode: true))) {
        if (w.length > 2 && w.length > best && words.contains(w)) {
          hit = c;
          best = w.length;
        }
      }
    }
  }
  return hit;
}

/// One line of a plan for several people: "Malik hamstring".
typedef PlanAsk = ({Client client, RegExp area});

/// "Malik hamstring, Jaylen calf, my linebacker shoulder" in parts that each
/// name a body area (v7 `LE-teams` `multi`). Empty when there are fewer than
/// two, or when a safety word means the server has to ask first.
List<({String text, RegExp area})> planParts(String text) {
  final s = text.trim().toLowerCase().replaceAll('’', "'");
  if (_safety.hasMatch(s)) return const [];
  final parts = [
    for (final part in s.split(RegExp(r'\s*(?:[,;\n]|\band\b|\bthen\b)\s*')))
      if (padAreaPatternIn(part) case final area?) (text: part, area: area),
  ];
  return parts.length < 2 ? const [] : parts;
}

/// Who each part is for: a name, else a position ("my linebacker") from
/// [positions] (client id → position names). The same person can have a second
/// body area; an exact repeat is dropped. Empty under two lines.
List<PlanAsk> planLines(
    List<({String text, RegExp area})> parts, List<Client> clients,
    [Map<String, List<String>> positions = const {}]) {
  final seen = <String>{};
  final out = <PlanAsk>[];
  for (final part in parts) {
    final who = clientNamedIn(part.text, clients) ??
        clients
            .where((c) => (positions[c.id] ?? const []).any((name) {
                  final w = name
                      .trim()
                      .toLowerCase()
                      .replaceFirst(RegExp(r's$'), '');
                  return w.length > 3 && part.text.contains(w);
                }))
            .firstOrNull;
    if (who == null) continue;
    if (seen.add('${who.id}|${part.area.pattern}')) {
      out.add((client: who, area: part.area));
    }
  }
  return out.length < 2 ? const [] : out;
}

/// The body areas it can name (v7 `AREAS`), most specific first.
final List<RegExp> _areas = [
  RegExp(r'\bforearms?\b|\belbows?\b'),
  RegExp(r'\bwrists?\b|\bhands?\b|\bgrip\b'),
  RegExp(r'\bbiceps?\b|\btriceps?\b|\bupper arms?\b'),
  RegExp(r'\bneck\b|\btraps?\b|\btrapezius\b'),
  RegExp(r'\bshoulders?\b|\brotator\b|\bdelts?\b|\bdeltoids?\b'),
  RegExp(r'\blow(er)?[- ]?back\b|\blumbar\b|\bback\b'),
  RegExp(r'\bhips?\b|\bglutes?\b'),
  RegExp(r'\bhamstrings?\b|\bhammy\b'),
  RegExp(r'\bknees?\b|\bquads?\b'),
  RegExp(r'\bcalf\b|\bcalves\b|\bankles?\b|\bachilles\b|\bfeet\b|\bfoot\b'),
];

/// The area pattern [lower] mentions; a body part whose own name matches the
/// same pattern is the one meant.
RegExp? padAreaPatternIn(String lower) =>
    _areas.where((r) => r.hasMatch(lower)).firstOrNull;

/// "before" / "after" words → the support type; null when it does not say.
bool? wantsActivation(String lower) {
  if (RegExp(
          r'\bactivat|\bbefore\b|\bwarm|\bpre[- ]?(game|workout|training)\b|\bprime\b')
      .hasMatch(lower)) {
    return true;
  }
  if (RegExp(r'\brecover|\bafter\b|\bsore|\btight|\bease\b|\bdiscomfort')
      .hasMatch(lower)) {
    return false;
  }
  return null;
}
