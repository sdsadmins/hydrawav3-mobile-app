import 'package:flutter_test/flutter_test.dart';
import 'package:hydrawav3/features/session_coach/domain/session_coach_models.dart';

/// The Mirror checkbox shows the saved set on the OTHER side only (admin
/// saves left → app shows right), never both sides at once.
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
  });  // Web parity (addSessionCoach `mirrorMuscleContent`): a muscle with one
  // pad shows on the other side in the opposite colour, its Sun as a Moon.
  test('saved left Sun shows on the right only, as a Moon, colours swapped',
      () {
    final set = option1.mirrored();
    expect(set.muscles, hasLength(1)); // not both sides
    final m = set.muscles.single;
    expect(m.muscleName, 'Extensor digiti minimi (Right)');
    expect(m.meshNames, ['Extensor digiti minimi.r']);
    expect(m.side, 'right');
    expect(m.bodySide, 'right');
    expect(m.muscleColor, '#3B82F6'); // red muscle → blue
    expect(m.sun, isNull);
    expect(m.moon!['type'], 'moon');
    expect(m.moon!['position'], [-0.2601, 0.2228, 0.0099]);
    expect(m.moon!['normal'], [0.5824, 0.0833, 0.8086]);
    expect(m.moon!['mesh'], 'flexor carpi radialis.r');
    expect(m.moon!['side'], 'right');
    expect(m.moonColor, '#818CF8'); // red Sun → indigo Moon
    expect(set.markers.single['type'], 'moon');
    expect(set.markers, hasLength(1));
    expect(set.muscleHighlights.map((h) => h['meshes']), [
      ['Extensor digiti minimi.r'],
    ]);
    // Named from where the pad sits (its own mesh/region), flipped.
    expect(set.padLabels.single.muscleName, 'Flexor carpi radialis (Right)');
  });

  test('a Sun + Moon pair moves across with the same pad colours', () {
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
    final m = set.muscles.single;
    expect(m.muscleName, 'Right Soleus');
    expect(m.meshNames, ['Soleus muscle.r']);
    expect((m.sun!['position'] as List).first, -0.1);
    expect((m.moon!['position'] as List).first, -0.12);
    expect(m.sunColor, '#818CF8');
    expect(m.moonColor, '#EF4444');
    expect(m.sun!['type'], 'sun');
    expect(m.muscleColor, '#3B82F6'); // the muscle still swaps red → blue
    expect(set.markers, hasLength(2));
  });

  test('centre muscles stay, sided muscles swap, nothing is added', () {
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
      'Rectus abdominis (Right)',
    ]);
    expect(set.muscles.first.meshNames, ['Linea alba']);
  });

  test('no sided muscle: the set is shown as saved', () {
    const set = CoachSet(id: 's', name: 'S', muscles: [
      CoachMuscle(muscleId: 'd', muscleName: 'Diaphragm'),
    ]);
    expect(identical(set.mirrored(), set), isTrue);
  });

  test('a set saved on the right flips to the left', () {
    final set = CoachSet(id: 's', name: 'S', muscles: [
      CoachMuscle(
        muscleId: 'sol',
        muscleName: 'Soleus (Right)',
        meshNames: const ['Soleus muscle.r'],
        sun: pad('sun', -0.1),
      ),
    ]).mirrored();
    expect(set.muscles.single.muscleName, 'Soleus (Left)');
    expect(set.muscles.single.meshNames, ['Soleus muscle.l']);
  });



  test('mirroredSets is a no-op when off', () {
    final sets = [option1];
    expect(identical(mirroredSets(sets, mirror: false), sets), isTrue);
    expect(mirroredSets(sets, mirror: true).single.muscles.single.muscleName,
        'Extensor digiti minimi (Right)');
  });

  // Lower Back · Option 3 (QA 2026-12-15): the Sun muscle has no side in
  // the data, the Moon muscle does. Mirror moved only the Moon.
  Map<String, dynamic> bare(String type, double x) => {
        'id': '${type}_bare',
        'type': type,
        'position': [x, 0.9, -0.12],
        'normal': [0.0, 0.0, -1.0],
      };

  test('a muscle with no side takes it from its pad and flips', () {
    final set = CoachSet(id: 'lb', name: 'Option 3', muscles: [
      CoachMuscle(
          muscleId: 'lat',
          muscleName: 'Latissimus dorsi',
          sun: bare('sun', 0.06)),
      CoachMuscle(
          muscleId: 'gm',
          muscleName: 'Gluteus maximus (Left)',
          muscleColor: '#3B82F6',
          moon: bare('moon', 0.09)),
    ]);
    final lat = set.muscles.first;
    expect(lat.bodySide, 'left');
    // normal view lights the left one only, not both sides
    expect(set.muscleHighlights.first['name'], 'Latissimus dorsi (Left)');

    final m = set.mirrored();
    expect(m.muscles.map((x) => x.muscleName),
        ['Latissimus dorsi (Right)', 'Gluteus maximus (Right)']);
    expect(m.muscleHighlights.first['name'], 'Latissimus dorsi (Right)');
    // as on the web: the colours swap, the Sun on the back becomes a Moon
    // and the Moon on the glute becomes a Sun
    final mLat = m.muscles.first, glute = m.muscles.last;
    expect(mLat.muscleColor, '#3B82F6');
    expect(glute.muscleColor, '#EF4444');
    expect(mLat.sun, isNull);
    expect(mLat.moon!['position'], [-0.06, 0.9, -0.12]);
    expect(glute.moon, isNull);
    expect(glute.sun!['position'], [-0.09, 0.9, -0.12]);
  });

  test('a pad on the midline keeps its muscle in place', () {
    final set = CoachSet(id: 'c', name: 'C', muscles: [
      CoachMuscle(
          muscleId: 'es',
          muscleName: 'Erector spinae',
          sun: bare('sun', 0.005)),
      CoachMuscle(
          muscleId: 'gm',
          muscleName: 'Gluteus maximus (Left)',
          moon: bare('moon', 0.09)),
    ]);
    expect(set.muscles.first.bodySide, isNull);
    expect(set.muscleHighlights.first['name'], 'Erector spinae');
    expect(set.mirrored().muscles.first.muscleName, 'Erector spinae');
  });
}
