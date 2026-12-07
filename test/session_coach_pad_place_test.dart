import 'package:flutter_test/flutter_test.dart';
import 'package:hydrawav3/features/session_coach/domain/session_coach_models.dart';

/// Pads are named from their own stored location (`mesh` / `region`), not
/// from the muscle entry they are stored under. Live Shoulder coach
/// 6b0ffa7d09eb19d0ae7d15ea (2026-12-07).
void main() {
  Map<String, dynamic> pad(String type, String mesh, String region,
          [String side = 'left']) =>
      {
        'id': '$type-$mesh',
        'type': type,
        'position': [0.1, 0.6, 0.0],
        'normal': [0, 0, 1],
        'mesh': mesh,
        'region': region,
        'side': side,
      };

  test('Option 2: Moon on the trapezius shows the trapezius, not the deltoid',
      () {
    final set = CoachSet(id: 'o2', name: 'Option 2', muscles: [
      CoachMuscle(
        muscleId: 'cd',
        muscleName: 'Clavicular part of deltoid (Left)',
        meshNames: const ['Clavicular part of deltoid muscle.l'],
        sun: pad('sun', 'clavicular part of deltoid muscle.l',
            'clavicular part of deltoid'),
        moon: pad('moon', 'transverse part of trapezius muscle.l',
            'transverse part of trapezius'),
      ),
      const CoachMuscle(
        muscleId: 'ss',
        muscleName: 'Supraspinatus (Left)',
        meshNames: ['Supraspinatus muscle.l'],
      ),
    ]);
    expect(set.padLabels.map((p) => '${p.type} · ${p.muscleName}'), [
      'sun · Clavicular part of deltoid (Left)',
      'moon · Transverse part of trapezius (Left)',
    ]);
    expect(set.moonMuscles, ['Transverse part of trapezius (Left)']);
  });

  test('Option 6: Moon on a muscle of the set shows that muscle', () {
    final set = CoachSet(id: 'o6', name: 'Option 6', muscles: [
      CoachMuscle(
        muscleId: 'sh',
        muscleName: 'Short head of biceps brachii (Left)',
        meshNames: const ['Short head of biceps brachii.l'],
        sun: pad('sun', 'short head of biceps brachii.l',
            'short head of biceps brachii'),
        moon: pad('moon', 'long head of biceps brachii.l',
            'long head of biceps brachii'),
      ),
      const CoachMuscle(
        muscleId: 'lh',
        muscleName: 'Long head of biceps brachii (Left)',
        meshNames: ['Long head of biceps brachii.l'],
      ),
    ]);
    expect(set.padLabels.map((p) => p.muscleName), [
      'Short head of biceps brachii (Left)',
      'Long head of biceps brachii (Left)',
    ]);
  });

  test('a pad without mesh or region keeps the muscle it is stored under', () {
    const set = CoachSet(id: 's', name: 'S', muscles: [
      CoachMuscle(
        muscleId: 'g',
        muscleName: 'Gastrocnemius (Left)',
        sun: {
          'id': 'p',
          'type': 'sun',
          'position': [0, 0, 0]
        },
      ),
    ]);
    expect(set.padLabels.single.muscleName, 'Gastrocnemius (Left)');
  });

  test('mirrored: the place flips side too', () {
    final set = CoachSet(id: 'o2', name: 'Option 2', muscles: [
      CoachMuscle(
        muscleId: 'cd',
        muscleName: 'Clavicular part of deltoid (Left)',
        meshNames: const ['Clavicular part of deltoid muscle.l'],
        moon: pad('moon', 'transverse part of trapezius muscle.l',
            'transverse part of trapezius'),
      ),
    ]).mirrored();
    expect(set.padLabels.single.muscleName,
        'Transverse part of trapezius (Right)');
  });
}
