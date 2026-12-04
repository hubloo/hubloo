import { query } from '@anthropic-ai/claude-agent-sdk';
import { describe, it } from 'vitest';

import { Inbox } from './inbox.js';

describe('the query of the SDK', () => {
  it('offers the channel of its controls, which a send now and a named stop go through', async ({
    expect,
  }) => {
    const inbox = new Inbox<never>();
    // A claude that exits at once: the query is only looked at, never run.
    const agent = query({
      prompt: inbox,
      options: { pathToClaudeCodeExecutable: '/usr/bin/false' },
    });
    try {
      expect(typeof (agent as unknown as { request?: unknown }).request).toBe('function');
    } finally {
      inbox.end();
      agent.close();
      await Promise.allSettled([agent.next()]);
    }
  });
});
