import 'package:flutter_test/flutter_test.dart';
import 'package:hydrawav3/features/session_coach/domain/session_coach_models.dart';

/// The Mirror checkbox must show exactly what the website's Session Coach
/// "Mirror" previews (Hydrawav3-ai addSessionCoach.tsx).
void main() {
  // `GET /session-coach/:id` (Wrist, 2026-12-03), Support recovery · Option 1.
  final option1 = CoachSet.fromJson({
    'id': 'o1',
    'name': 'Option 1',
    'muscles': [
      {
        'muscleId': 'edm',
        'muscleName': 'Extensor digiti minimi (Left)',
        'sun': {
          'id': 'pad_mx6168jyzlxab',
          'type': 'sun',
          'position': [0.2601, 0.2228, 0.0099],
          'normal': [-0.5824, 0.0833, 0.8086],
          'mesh': 'flexor carpi radialis.l',
          'region': 'flexor carpi radialis',
          'facing': 'front',
          'side': 'left',
        },
        'side': 'left',
        'muscleColor': '#EF4444',
        'sunColor': '#EF4444',
        'moonColor': '#818CF8',
        'meshMuscleName': 'Extensor digiti minimi.l',
      },
    ],
  });

  Map<String, dynamic> pad(String type, double x) => {
        'id': '${type}_$x',
        'type': type,
        'position': [x, 1.0, 0.1],
        'normal': [0.5, 0.0, 0.8],
        'mesh': 'Soleus muscle.${x > 0 ? 'l' : 'r'}',
        'side': x > 0 ? 'left' : 'right',
      };

  test('API mesh link and side are read', () {
    final m = option1.muscles.single;
    expect(m.meshNames, ['Extensor digiti minimi.l']);
    expect(m.side, 'left');
    expect(m.bodySide, 'left');
    expect(option1.muscleHighlights.single['meshes'],
        ['Extensor digiti minimi.l']);
  });

  test('a single Sun mirrors to a Moon on the other side, opposite colours',
      () {
    final set = option1.mirrored();
    expect(set.muscles, hasLength(2));
    final src = set.muscles.first;
    final twin = set.muscles.last;
    expect(src.muscleName, 'Extensor digiti minimi (Left)'); // untouched
    expect(twin.muscleName, 'Extensor digiti minimi (Right)');
    expect(twin.meshNames, ['Extensor digiti minimi.r']);
    expect(twin.side, 'right');
    expect(twin.muscleColor, '#3B82F6'); // red muscle → blue
    expect(twin.sun, isNull);
    expect(twin.moon!['type'], 'moon');
    expect(twin.moon!['position'], [-0.2601, 0.2228, 0.0099]);
    expect(twin.moon!['normal'], [0.5824, 0.0833, 0.8086]);
    expect(twin.moon!['mesh'], 'flexor carpi radialis.r');
    expect(twin.moon!['side'], 'right');
    expect(twin.moon!['id'], isNot(src.sun!['id']));
    expect(twin.moonColor, '#818CF8'); // red Sun → indigo Moon
    // Both sides drawn: two pads, two highlighted muscles.
    expect(set.markers, hasLength(2));
    expect(set.muscleHighlights.map((h) => h['meshes']), [
      ['Extensor digiti minimi.l'],
      ['Extensor digiti minimi.r'],
    ]);
  });

  test('a Sun + Moon pair is copied across with the same colours', () {
    final set = CoachSet(id: 's', name: 'S', muscles: [
      CoachMuscle(
        muscleId: 'sol',
        muscleName: 'Left Soleus',
        meshNames: const ['Soleus muscle.l'],
        sun: pad('sun', 0.1),
        moon: pad('moon', 0.12),
        sunColor: '#818CF8',
        moonColor: '#EF4444',
      ),
    ]).mirrored();
    final twin = set.muscles.last;
    expect(twin.muscleName, 'Right Soleus');
    expect(twin.meshNames, ['Soleus muscle.r']);
    expect(twin.sun!['type'], 'sun');
    expect(twin.moon!['type'], 'moon');
    expect((twin.sun!['position'] as List).first, -0.1);
    expect(twin.sunColor, '#818CF8');
    expect(twin.moonColor, '#EF4444');
    expect(set.markers, hasLength(4));
  });

  test('centre muscles are not copied', () {
    final set = const CoachSet(id: 's', name: 'S', muscles: [
      CoachMuscle(
          muscleId: 'la', muscleName: 'Linea alba', meshNames: ['Linea alba']),
      CoachMuscle(
          muscleId: 'ra',
          muscleName: 'Rectus abdominis (Left)',
          meshNames: ['Rectus abdominis muscle.l']),
    ]).mirrored();
    expect(set.muscles.map((m) => m.muscleName), [
      'Linea alba',
      'Rectus abdominis (Left)',
      'Rectus abdominis (Right)',
    ]);
  });

  test('no sided muscle: the set is shown as saved', () {
    const set = CoachSet(id: 's', name: 'S', muscles: [
      CoachMuscle(muscleId: 'd', muscleName: 'Diaphragm'),
    ]);
    expect(identical(set.mirrored(), set), isTrue);
  });

  test('right-heavy set mirrors right → left', () {
    final set = CoachSet(id: 's', name: 'S', muscles: [
      CoachMuscle(
        muscleId: 'sol',
        muscleName: 'Soleus (Right)',
        meshNames: const ['Soleus muscle.r'],
        sun: pad('sun', -0.1),
      ),
    ]).mirrored();
    expect(set.muscles.last.muscleName, 'Soleus (Left)');
    expect(set.muscles.last.meshNames, ['Soleus muscle.l']);
  });

  test('Sun on one side + Moon on the twin is left as placed', () {
    final set = CoachSet(id: 's', name: 'S', muscles: [
      CoachMuscle(
          muscleId: 'l',
          muscleName: 'Soleus (Left)',
          meshNames: const ['Soleus muscle.l'],
          sun: pad('sun', 0.1)),
      CoachMuscle(
          muscleId: 'r',
          muscleName: 'Soleus (Right)',
          meshNames: const ['Soleus muscle.r'],
          moon: pad('moon', -0.1)),
    ]);
    final m = set.mirrored();
    expect(m.muscles, hasLength(2));
    expect(m.markers.map((x) => x['id']), set.markers.map((x) => x['id']));
  });

  test('mirroredSets is a no-op when off', () {
    final sets = [option1];
    expect(identical(mirroredSets(sets, mirror: false), sets), isTrue);
    expect(mirroredSets(sets, mirror: true).single.muscles, hasLength(2));
  });
}
