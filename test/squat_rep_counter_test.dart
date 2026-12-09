import 'package:flutter_test/flutter_test.dart';
import 'package:personal_fitness_tracker/services/squat_rep_counter.dart';

void main() {
  group('SquatRepCounter', () {
    test('counts one repetition after a full down-and-up movement', () {
      final counter = SquatRepCounter();

      expect(counter.registerKneeAngle(170), isFalse);
      expect(counter.registerKneeAngle(90), isFalse);
      expect(counter.registerKneeAngle(170), isTrue);
      expect(counter.repetitions, 1);
    });

    test('does not count partial or repeated standing positions', () {
      final counter = SquatRepCounter();

      counter.registerKneeAngle(170);
      counter.registerKneeAngle(120);
      counter.registerKneeAngle(170);
      counter.registerKneeAngle(90);
      counter.registerKneeAngle(90);
      counter.registerKneeAngle(170);

      expect(counter.repetitions, 1);
    });
  });
}
