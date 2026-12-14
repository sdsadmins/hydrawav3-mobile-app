import 'package:flutter_test/flutter_test.dart';
import 'package:hydrawav3/features/session/domain/session_model.dart';
import 'package:hydrawav3/features/session/presentation/widgets/session_outcome_gate.dart';
import 'package:hydrawav3/features/session/services/session_engine.dart';

void main() {
  SessionEngineState at(SessionStatus st, int elapsed) => SessionEngineState(
        deviceStatuses: {'a': st},
        deviceTimers: {
          'a': TimerState(
            totalDuration: const Duration(seconds: 600),
            elapsed: Duration(seconds: elapsed),
          ),
        },
      );

  test('a paused run is never treated as over', () {
    expect(runStillGoing(at(SessionStatus.paused, 300))!.held, isTrue);
    expect(runStillGoing(at(SessionStatus.paused, 600))!.held, isTrue);
  });

  test('a resumed run with time left is still going', () {
    final g = runStillGoing(at(SessionStatus.running, 590))!;
    expect(g.held, isFalse);
    expect(g.left, const Duration(seconds: 10));
  });

  test('a run with no time left, or already ended, is over', () {
    expect(runStillGoing(at(SessionStatus.running, 600)), isNull);
    expect(runStillGoing(at(SessionStatus.stopped, 100)), isNull);
    expect(runStillGoing(const SessionEngineState()), isNull);
  });
}
