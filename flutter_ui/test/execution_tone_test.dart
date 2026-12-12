import 'package:dsh_native_chat/src/model/chat_model.dart';
import 'package:dsh_native_chat/src/ui/execution_group.dart';
import 'package:flutter_test/flutter_test.dart';

ToolRun _t(int i, ToolStatus status) =>
    ToolRun(id: 't$i', name: 'bash', status: status);

List<ToolRun> _mix(int ok, int failed, {int cancelled = 0, int running = 0}) {
  var i = 0;
  return [
    for (var n = 0; n < ok; n++) _t(i++, ToolStatus.complete),
    for (var n = 0; n < failed; n++) _t(i++, ToolStatus.failed),
    for (var n = 0; n < cancelled; n++) _t(i++, ToolStatus.cancelled),
    for (var n = 0; n < running; n++) _t(i++, ToolStatus.running),
  ];
}

/// A run of tool calls normally has a few failures. Red for any single
/// failure made ordinary work look broken, so the mark follows the share of
/// finished steps that succeeded: >=65% normal, 25-65% warn, <25% bad.
void main() {
  test('three of four succeeding stays normal', () {
    expect(executionToneOf(_mix(3, 1)), ExecutionTone.done);
  });

  test('exactly 65% is normal, just under is warn', () {
    expect(executionToneOf(_mix(13, 7)), ExecutionTone.done);
    expect(executionToneOf(_mix(12, 8)), ExecutionTone.warn);
  });

  test('exactly 25% warns, just under is bad', () {
    expect(executionToneOf(_mix(1, 3)), ExecutionTone.warn);
    expect(executionToneOf(_mix(1, 4)), ExecutionTone.bad);
  });

  test('every finished step failing is bad', () {
    expect(executionToneOf(_mix(0, 3)), ExecutionTone.bad);
  });

  test('running and cancelled steps are not outcomes', () {
    expect(executionToneOf(_mix(2, 0, cancelled: 3)), ExecutionTone.done);
    expect(executionToneOf(_mix(0, 2, running: 4)), ExecutionTone.bad);
    expect(executionToneOf(_mix(0, 0, running: 3)), ExecutionTone.done);
  });
}
