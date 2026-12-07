import { create } from '@bufbuild/protobuf';
import { describe, it } from 'vitest';

import {
  type Event,
  ToolDefinitionSchema,
  ToolResultSchema,
} from './gen/hubloo/runner/v1/runner_pb.js';
import { AgentTools } from './tools.js';

const ask = create(ToolDefinitionSchema, {
  name: 'ask',
  inputSchemaJson: JSON.stringify({ type: 'object' }),
  waitsForUser: true,
});

const abandoned = {
  content: [{ type: 'text', text: 'the agent cancelled the call' }],
  isError: true,
};

describe.concurrent('AgentTools', () => {
  it('keeps what it answered a call the agent abandoned, whatever comes after', async ({
    expect,
  }) => {
    const events: Event[] = [];
    const tools = new AgentTools((event) => events.push(event), 5);
    const [call] = tools.sdkTools([ask]);
    const abort = new AbortController();

    const answer = call?.handler({}, { signal: abort.signal });
    abort.abort();
    tools.answer(create(ToolResultSchema, { invocationId: 'inv_1', outputText: 'Approved.' }));
    tools.cancelAll();

    expect(await answer).toEqual(abandoned);
    expect(events.map((event) => event.event.case)).toEqual(['toolInvocation', 'toolCancelled']);
  });

  it('never sends the service a call the agent abandoned before it ran', async ({ expect }) => {
    const events: Event[] = [];
    const tools = new AgentTools((event) => events.push(event), 5);
    const [call] = tools.sdkTools([ask]);

    const answer = await call?.handler({}, { signal: AbortSignal.abort() });

    expect(answer).toEqual(abandoned);
    expect(events).toHaveLength(1);
    const cancelled = events[0]?.event;
    expect(cancelled?.case === 'toolCancelled' && cancelled.value.invocationId).toBe('inv_1');
  });
});
