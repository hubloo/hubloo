import type {
  Options,
  PermissionResult,
  Query,
  SDKMessage,
  SDKUserMessage,
} from '@anthropic-ai/claude-agent-sdk';

import type { QueryFunction } from '../session.js';

/** What a fake agent saw and did, for the assertions of a test. */
export interface FakeAgent {
  options: Options | undefined;
  received: SDKUserMessage[];
  interrupts: number;
  modes: string[];
  models: (string | undefined)[];
  permissions: PermissionResult[];
}

/**
 * A fake of the SDK's query: for each message of the user it reads, it asks to run the tool named
 * by the message when it starts with "tool:", then answers with an assistant message. It fails
 * when told "fail".
 */
export function fakeQuery(): { start: QueryFunction; agent: FakeAgent } {
  const agent: FakeAgent = {
    options: undefined,
    received: [],
    interrupts: 0,
    modes: [],
    models: [],
    permissions: [],
  };
  const start: QueryFunction = ({ prompt, options }) => {
    agent.options = options;
    async function* run(): AsyncGenerator<SDKMessage, void> {
      for await (const message of prompt) {
        agent.received.push(message);
        const text = typeof message.message.content === 'string' ? message.message.content : '';
        if (text === 'fail') {
          throw new Error('the agent failed');
        }
        if (text.startsWith('tool:') && options.canUseTool !== undefined) {
          const result = await options.canUseTool(
            text.slice('tool:'.length),
            { command: 'ls' },
            {
              signal: new AbortController().signal,
              toolUseID: 'toolu_1',
              requestId: 'req_1',
              suggestions: [
                { type: 'addRules', rules: [], behavior: 'allow', destination: 'localSettings' },
              ],
            },
          );
          if (result !== null) {
            agent.permissions.push(result);
          }
        }
        yield {
          type: 'assistant',
          message: { content: [{ type: 'text', text: `echo ${text}` }] },
        } as unknown as SDKMessage;
      }
    }
    const generator = run();
    return Object.assign(generator, {
      interrupt: async () => {
        agent.interrupts += 1;
        await Promise.resolve();
      },
      setPermissionMode: async (mode: string) => {
        agent.modes.push(mode);
        await Promise.resolve();
      },
      setModel: async (model?: string) => {
        agent.models.push(model);
        await Promise.resolve();
      },
    }) as unknown as Query;
  };
  return { start, agent };
}
