import 'package:flutter_test/flutter_test.dart';
import 'package:hydrawav3/features/session_coach/domain/session_coach_models.dart';

/// Live `GET session-coach/body-part/:id` (Neck, 2026-12-06) sends no
/// `meshMuscleName`; the website lights muscles from `GET muscle/bodyPart/:id`
/// instead. Option 3's "Rectus posterior major capitis" isn't in the name
/// list, so without the link nothing lit and the body stayed solid.
void main() {
  // Live `GET muscle/bodyPart/6973e89f484786d22308d7cb` (excerpt).
  final rows = [
    {
      '_id': 'rpmc-l',
      'name': 'Rectus posterior major capitis (Left)',
      'meshMuscleName': 'Rectus posterior major capitis muscle.l',
    },
    {
      '_id': 'rpmc-r',
      'name': 'Rectus posterior major capitis (Right)',
      'meshMuscleName': ['Rectus posterior major capitis muscle.r'],
    },
    {'_id': 'nolink', 'name': 'Something', 'meshMuscleName': null},
    {'_id': 'blank', 'name': 'Blank', 'meshMuscleName': ' '},
  ];

  SessionCoach neck({String? meshOnLeft}) => SessionCoach.fromJson({
        '_id': 'neck',
        'bodyPartId': {'_id': 'bp', 'partName': 'Neck'},
        'supportTypes': [kSupportRecovery],
        'sets': {
          kSupportRecovery: [
            {
              'id': 'o3',
              'name': 'Option 3',
              'muscles': [
                {
                  'muscleId': 'rpmc-r',
                  'muscleName': 'Rectus posterior major capitis (Right)',
                  'side': 'right',
                  'moon': {
                    'id': 'm',
                    'type': 'moon',
                    'position': [0.01, 1.6, -0.08],
                    'normal': [0, 0, -1],
                  },
                },
                {
                  'muscleId': 'rpmc-l',
                  'muscleName': 'Rectus posterior major capitis (Left)',
                  'side': 'left',
                  if (meshOnLeft != null) 'meshMuscleName': meshOnLeft,
                },
              ],
            },
          ],
        },
      });

  test('muscle rows → id to nodes, rows without a link left out', () {
    expect(parseMuscleMeshLinks(rows), {
      'rpmc-l': ['Rectus posterior major capitis muscle.l'],
      'rpmc-r': ['Rectus posterior major capitis muscle.r'],
    });
  });

  test('unlinked coach muscles get their nodes by muscle id', () {
    final coach = neck();
    expect(coach.hasMuscleWithoutMesh, isTrue);
    final linked = coach.withMeshLinks(parseMuscleMeshLinks(rows));
    expect(linked.hasMuscleWithoutMesh, isFalse);
    final set = linked.setsFor(kSupportRecovery).single;
    expect(set.muscleHighlights.map((h) => h['meshes']), [
      ['Rectus posterior major capitis muscle.r'],
      ['Rectus posterior major capitis muscle.l'],
    ]);
    // Pads, colours and names are untouched.
    expect(set.markers, hasLength(1));
    expect(
        set.muscles.first.muscleName, 'Rectus posterior major capitis (Right)');
  });

  test('a link the coach already carries is kept', () {
    final linked = neck(meshOnLeft: 'Own link.l')
        .withMeshLinks(parseMuscleMeshLinks(rows));
    expect(linked.setsFor(kSupportRecovery).single.muscles.last.meshNames,
        ['Own link.l']);
  });

  test('no links: coach unchanged', () {
    final linked = neck().withMeshLinks(const {});
    expect(linked.hasMuscleWithoutMesh, isTrue);
  });
}
