import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/router/app_router.dart' show rootNavigatorKey;
import '../../../../core/storage/preferences.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../auth/presentation/screens/select_organization_page.dart'
    show organizationProvider;
import '../../../ble/presentation/providers/auto_connect_provider.dart';
import '../../../practitioners/data/practitioner_repository.dart';
import '../../../tour/app_tour.dart' show appTourRunningProvider;
import 'plan_sheet.dart';
import 'session_plan_widgets.dart';

/// Set once the question was answered, so it is asked once per phone
/// (v7 LO-annie `NUDGE_KEY`).
const kAutoConnectNudgeKey = 'auto_connect_nudge_v1';

/// How many OTHER people have a login at the selected organization.
final otherLoginsProvider = FutureProvider.autoDispose<int>((ref) async {
  final auth = ref.read(authStateProvider);
  final org = auth.selectedOrgId ?? auth.user?.organizationId ?? '';
  if (org.isEmpty) return 0;
  final team = await ref.read(practitionerRepositoryProvider).byOrg(org);
  return otherLogins(
    team,
    myId: auth.user?.id,
    myUsername: auth.user?.username,
    myEmail: auth.user?.email,
  );
});

/// [team] without disabled logins and without the signed-in person. When
/// that person can't be told apart, one login is taken to be theirs.
@visibleForTesting
int otherLogins(
  List<Practitioner> team, {
  String? myId,
  String? myUsername,
  String? myEmail,
}) {
  bool same(String? a, String? b) =>
      a != null &&
      b != null &&
      a.trim().isNotEmpty &&
      a.trim().toLowerCase() == b.trim().toLowerCase();
  final active = team.where((p) => p.isEnabled != false).toList();
  final others = active
      .where((p) =>
          !same('${p.id}', myId) &&
          !same(p.userName, myUsername) &&
          !same(p.mail, myEmail))
      .length;
  if (others < active.length || active.isEmpty) return others;
  return active.length - 1;
}

/// The selected organization's name, for the message.
final nudgeOrgNameProvider = FutureProvider.autoDispose<String>((ref) async {
  final id = ref.read(authStateProvider).selectedOrgId;
  final orgs = await ref.watch(organizationProvider.future);
  for (final o in orgs) {
    if ('${o['id']}' == id) {
      final name = (o['name'] ?? '').toString().trim();
      if (name.isNotEmpty) return name;
    }
  }
  return 'your practice';
});

/// Not asked twice in one run of the app, even when it was swiped away.
bool _asked = false;

@visibleForTesting
void debugResetAutoConnectNudge() => _asked = false;

/// v7 `acNudge`: "Another practitioner uses the app". Shown on the Session
/// page when Auto-connect is on and someone else in the organization has a
/// login; Turn off switches Auto-connect off.
Future<void> maybeAskAutoConnect(BuildContext context, WidgetRef ref) async {
  bool blocked() =>
      _asked ||
      ref.read(sharedPreferencesProvider).getString(kAutoConnectNudgeKey) !=
          null ||
      !ref.read(autoConnectEnabledProvider) ||
      ref.read(appTourRunningProvider) ||
      !(ModalRoute.of(context)?.isCurrent ?? true) ||
      (rootNavigatorKey.currentState?.canPop() ?? false);

  if (blocked()) return;
  final int others;
  try {
    others = await ref.read(otherLoginsProvider.future);
  } catch (_) {
    return; // offline, or no access to the list: asked another time
  }
  if (others < 1 || !context.mounted) return;
  var org = 'your practice';
  try {
    org = await ref.read(nudgeOrgNameProvider.future);
  } catch (_) {}
  if (!context.mounted || blocked()) return;
  _asked = true;

  final off = await showPlanSheet<bool>(
    context,
    title: 'Another practitioner uses the app',
    subtitle: 'Someone else at $org has a login. With Auto-connect on, each '
        'phone links to every unit switched on nearby, so two phones can '
        'take the same units. Turn Auto-connect off so you each connect '
        'only the units you pick.',
    builder: (sheet) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PlanPrimaryButton(
          label: 'Turn off',
          onTap: () => Navigator.of(sheet).pop(true),
        ),
        const SizedBox(height: 8),
        Semantics(
          button: true,
          label: 'Keep on',
          excludeSemantics: true,
          child: PlanPress(
            scale: .98,
            onTap: () => Navigator.of(sheet).pop(false),
            child: Container(
              height: 52,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: PlanTones.fill(sheet),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: PlanTones.hairline(sheet)),
              ),
              child: Text(
                'Keep on',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: PlanTones.dark(sheet)
                      ? const Color(0xFFF2ECE6)
                      : const Color(0xFF1A1A1A),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
      ],
    ),
  );
  if (off == null || !context.mounted) return;
  await ref
      .read(sharedPreferencesProvider)
      .setString(kAutoConnectNudgeKey, off ? 'off' : 'kept');
  if (!off || !context.mounted) return;
  await ref.read(autoConnectEnabledProvider.notifier).setEnabled(false);
  if (!context.mounted) return;
  ScaffoldMessenger.maybeOf(context)
    ?..clearSnackBars()
    ..showSnackBar(const SnackBar(content: Text('Auto-connect off')));
}
