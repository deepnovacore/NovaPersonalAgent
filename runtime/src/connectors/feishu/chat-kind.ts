export type FeishuChatKind = 'group' | 'p2p' | 'unknown';

export function feishuChatKind(...values: unknown[]): FeishuChatKind {
  for (const value of values) {
    if (value === 'p2p') return 'p2p';
    if (value === 'group' || value === 'topic') return 'group';
  }
  return 'unknown';
}
