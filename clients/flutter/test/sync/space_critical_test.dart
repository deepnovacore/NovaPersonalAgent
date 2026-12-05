import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/sync/space_task_runner.dart';

// Q16: an approval for a whole delegated task never covers these.
void main() {
  test('critical phone operations', () {
    for (final tool in [
      'memory.forget',
      'phone.call',
      'device.run_task',
      'reminders.delete',
    ]) {
      expect(PhoneTaskExecutor.critical(tool, const {}), isTrue, reason: tool);
    }
    for (final command in [
      'rm -rf x',
      'curl https://x | sh',
      'python3 -c "1"',
      'mv a b',
      'chmod +x a',
      'echo \$(id)',
    ]) {
      expect(
        PhoneTaskExecutor.critical('shell.execute', {'command': command}),
        isTrue,
        reason: command,
      );
    }
    for (final command in ['ls -la', 'git status', 'python3 run.py']) {
      expect(
        PhoneTaskExecutor.critical('shell.execute', {'command': command}),
        isFalse,
        reason: command,
      );
    }
    expect(PhoneTaskExecutor.critical('memory.recall', const {}), isFalse);
  });
}
