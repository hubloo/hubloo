import type {
  McpSdkServerConfigWithInstance,
  Options,
  PermissionResult,
  Query,
  SDKMessage,
  SDKUserMessage,
} from '@anthropic-ai/claude-agent-sdk';
import { Client } from '@modelcontextprotocol/sdk/client/index.js';
import { InMemoryTransport } from '@modelcontextprotocol/sdk/inMemory.js';

import type { QueryFunction } from '../session.js';

/** What a fake agent saw and did, for the assertions of a test. */
export interface FakeAgent {
  options: Options | undefined;
  received: SDKUserMessage[];
  interrupts: number;
  modes: string[];
  models: (string | undefined)[];
  permissions: PermissionResult[];
  /** The signals of the permission requests, to abort them as the agent would. */
  aborts: AbortController[];
  toolResults: unknown[];
  closes: number;
}

/** How a fake agent behaves. */
export interface FakeBehaviour {
  /** Rejects every control: interrupt, setPermissionMode and setModel. */
  failControls?: boolean;
  /** The mode setPermissionMode answers it applied; none by default, as some hosts answer. */
  appliedMode?: string;
  /** Keeps running once the messages of the user have ended, until it is closed. */
  lingers?: boolean;
}

/**
 * A fake of the SDK's query: for each message of the user it reads, it asks to run the tool named
 * by the message when it starts with "tool:" (with the request already aborted when the name ends
 * with "!"), or calls the tool of the hubloo server named by the
 * message when it reads "call:<name> <json input>", or emits a system message when it reads
 * "system:<subtype>:<permission mode>", then answers with an assistant message. It
 * fails when told "fail".
 */
export function fakeQuery(behaviour: FakeBehaviour = {}): {
  start: QueryFunction;
  agent: FakeAgent;
} {
  const agent: FakeAgent = {
    options: undefined,
    received: [],
    interrupts: 0,
    modes: [],
    models: [],
    permissions: [],
    aborts: [],
    toolResults: [],
    closes: 0,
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
          const abort = new AbortController();
          agent.aborts.push(abort);
          const toolName = text.slice('tool:'.length);
          if (toolName.endsWith('!')) {
            abort.abort();
          }
          const result = await options.canUseTool(
            toolName,
            { command: 'ls' },
            {
              signal: abort.signal,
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
        if (text.startsWith('call:')) {
          agent.toolResults.push(await callTool(options, text.slice('call:'.length)));
        }
        if (text.startsWith('system:')) {
          const [subtype, permissionMode] = text.slice('system:'.length).split(':');
          yield { type: 'system', subtype, permissionMode } as unknown as SDKMessage;
        }
        yield {
          type: 'assistant',
          message: { content: [{ type: 'text', text: `echo ${text}` }] },
        } as unknown as SDKMessage;
      }
      if (behaviour.lingers === true) {
        await closed;
      }
    }
    const { promise: closed, resolve: close } = Promise.withResolvers<boolean>();
    const generator = run();
    return Object.assign(generator, {
      interrupt: async () => {
        agent.interrupts += 1;
        await control(behaviour);
      },
      setPermissionMode: async (mode: string) => {
        agent.modes.push(mode);
        await control(behaviour);
        return behaviour.appliedMode === undefined ? undefined : { mode: behaviour.appliedMode };
      },
      close: () => {
        agent.closes += 1;
        close(true);
      },
      setModel: async (model?: string) => {
        agent.models.push(model);
        await control(behaviour);
      },
    }) as unknown as Query;
  };
  return { start, agent };
}

/** Answers a control of the agent, or rejects it as an agent that has exited would. */
async function control(behaviour: FakeBehaviour): Promise<void> {
  await Promise.resolve();
  if (behaviour.failControls === true) {
    throw new Error('the agent has exited');
  }
}

/** The clients connected to the servers of the tests: a server connects only once. */
const clients = new WeakMap<object, Client>();

/** Calls a tool of the hubloo server of options, through an MCP client as the agent would. */
async function callTool(options: Options, call: string): Promise<unknown> {
  // The session gives the server whenever Start has tools, the only case a test calls one.
  const server = options.mcpServers?.['hubloo'] as McpSdkServerConfigWithInstance;
  let client = clients.get(server.instance);
  if (client === undefined) {
    const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
    client = new Client({ name: 'fake-agent', version: '1.0.0' });
    clients.set(server.instance, client);
    await server.instance.connect(serverTransport);
    await client.connect(clientTransport);
  }
  const [name = '', ...input] = call.split(' ');
  return client.callTool({
    name,
    arguments: JSON.parse(input.join(' ') || '{}') as Record<string, unknown>,
  });
}
