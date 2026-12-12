import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/sync/schedule_view.dart';

void main() {
  const space = ScheduleSpaceView(
    self: 'phone',
    members: {'phone', 'mac', 'pc'},
    owner: 'mac',
  );
  Map<String, dynamic> item(String? executor) => {
    if (executor != null) 'space': {'executor': executor},
  };

  test('a schedule counts for the device that runs it', () {
    expect(scheduleRunsOn(item('pc'), space), 'pc');
    expect(scheduleRunsOn(item('phone'), space), '');
    // Automatic goes to the background owner.
    expect(scheduleRunsOn(item('auto'), space), 'mac');
    expect(scheduleRunsOn(item(null), space), 'mac');
  });

  test('automatic with no known owner stays on this phone', () {
    const alone = ScheduleSpaceView(self: 'phone', members: {'phone', 'pc'});
    expect(scheduleRunsOn(item('auto'), alone), '');
    expect(scheduleRunsOn(item(null), ScheduleSpaceView.alone), '');
  });

  test('a device that left the Space hands its schedule to automatic', () {
    expect(scheduleRunsOn(item('gone'), space), 'mac');
  });
}
