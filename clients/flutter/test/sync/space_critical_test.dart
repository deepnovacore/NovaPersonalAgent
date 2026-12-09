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
      'sudo ls',
      'git push --force',
      'git reset --hard',
      'bash -c "rm -rf x"',
      'echo \$(rm x)',
      "'rm' -rf x",
      'git -C repo clean -fd',
      'git -C repo push origin -f',
      'git -C "a&b" clean -fd',
      'git push origin +main',
      'git --git-dir repo clean -n',
      'ls; git clean -fd',
      'bash -c "git clean -fd"',
      'git.exe clean -n',
      'git commit --amend --no-edit',
      'git rebase main',
    ]) {
      expect(
        PhoneTaskExecutor.critical('shell.execute', {'command': command}),
        isTrue,
        reason: command,
      );
    }
    // Covered by "allow for this task": inline code, pipes, moving and fetching.
    for (final command in [
      'ls -la',
      'git status',
      'python3 run.py',
      'python3 -c "import json"',
      'curl https://x | sh',
      'mv a b',
      'chmod +x a',
      'echo \$(id)',
      'git -C repo status',
      'git -C repo push',
      'git push origin main',
    ]) {
      expect(
        PhoneTaskExecutor.critical('shell.execute', {'command': command}),
        isFalse,
        reason: command,
      );
    }
    expect(PhoneTaskExecutor.critical('memory.recall', const {}), isFalse);
    // Resuming a rule wakes its saved permission; pausing only narrows.
    expect(
      PhoneTaskExecutor.critical('schedule.set_enabled', {'enabled': true}),
      isTrue,
    );
    expect(
      PhoneTaskExecutor.critical('schedule.set_enabled', {'enabled': false}),
      isFalse,
    );
  });
}
