/// Whether a message asks for something only tools can do: to-dos, the
/// calendar, reminders, schedules, search, files, connectors or MCP. The
/// on-device model has no tools, so the app says so once instead of letting
/// the model chat past it. A cheap keyword check: a miss only means no hint.
bool needsTools(String text) {
  final t = text.toLowerCase();
  return _patterns.any((p) => p.hasMatch(t));
}

final _patterns = [
  RegExp(r'待办|日程|日历|提醒我|闹钟|定时|每天.{0,6}点|每周|每晚|每早'),
  RegExp(r'搜一下|搜索|查一下|联网|新闻|天气'),
  RegExp(r'文件|网页|打开.{0,8}(app|应用)|截图'),
  RegExp(r'mcp|工具|连接器|github|notion|飞书'),
  RegExp(
    r'\b(to-?do|remind me|reminder|calendar|schedule|every (day|week|morning|evening|night)|search|look up|news|weather|file|web ?page|mcp|tool|connector)\b',
  ),
];
