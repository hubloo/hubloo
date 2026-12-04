import type {
  McpSdkServerConfigWithInstance,
  ModelInfo,
  Options,
  PermissionResult,
  PermissionUpdate,
  Query,
  RewindFilesResult,
  SDKMessage,
  SDKUserMessage,
  SessionMessage,
  SlashCommand,
} from '@anthropic-ai/claude-agent-sdk';
import { Client } from '@modelcontextprotocol/sdk/client/index.js';
import { InMemoryTransport } from '@modelcontextprotocol/sdk/inMemory.js';

import type { AgentSdk } from '../session.js';
import type { ForkLink } from '../transcripts.js';

/** What a fake agent saw and did, for the assertions of a test. */
export interface FakeAgent {
  options: Options | undefined;
  received: SDKUserMessage[];
  interrupts: number;
  modes: string[];
  models: (string | undefined)[];
  /** The model each message of the user was taken with, as getSettings would tell it. */
  turnModels: (string | undefined)[];
  permissions: PermissionResult[];
  /** The signals of the permission requests, to abort them as the agent would. */
  aborts: AbortController[];
  toolResults: unknown[];
  closes: number;
  /** The options of every agent started, in order; options is the last of them. */
  starts: Options[];
  /** The messages of each session, by identifier, as the SDK would read them back. */
  transcripts: Map<string, SessionMessage[]>;
  /** The messages of the user the files were rewound to. */
  rewinds: string[];
  /** The sessions forked, with the message the copy ends at. */
  forks: { sessionId: string; upToMessageId: string | undefined; dir: string | undefined }[];
  /** Where the entries forks copied come from, by session and by their identifier there. */
  links: Map<string, Map<string, ForkLink>>;
  /** The configuration folders the fork links were read from. */
  configDirectories: string[];
  /** The messages the agent took in between two steps of a turn, by identifier. */
  folded: string[];
  /** The messages taken out of the queue of the agent before it took them, by identifier. */
  withdrawn: string[];
  /** The messages waiting in the queue of the agent, by identifier. */
  queued: () => string[];
  /** Ends the step of a turn the agent is in, or the next one it comes to. */
  step: () => void;
}

/** How a fake agent behaves. */
export interface FakeBehaviour {
  /** Rejects every control: interrupt, setPermissionMode and setModel. */
  failControls?: boolean;
  /** The mode setPermissionMode answers it applied; none by default, as some hosts answer. */
  appliedMode?: string;
  /** Keeps running once the messages of the user have ended, until it is closed. */
  lingers?: boolean;
  /** What rewindFiles answers to a preview; the files it would rewind by default. */
  rewind?: RewindFilesResult;
  /** What rewindFiles answers to a rewind; as Claude Code, no file nor line by default. */
  applied?: RewindFilesResult;
  /** Fails when given this message, as an agent that crashes on it. */
  failsOn?: string;
  /** Answers nothing to this message until it is closed. */
  stallsOn?: string;
  /** Works on this message until it is interrupted, as a long turn of a model. */
  worksOn?: string;
  /** Exits with an error once the messages of the user end, whatever its last turn. */
  exitsWithError?: boolean;
  /**
   * Reads the messages of the user only a while after it starts, as the SDK writes them to Claude
   * Code once its initialization is written, while a control asked meanwhile goes first.
   */
  readsLate?: boolean;
  /** What supportedModels answers. */
  models?: ModelInfo[];
  /** What getSettings answers, which the agent serves only when set; 'refused' makes it fail, and
   * 'stalls' never answers. */
  settings?: unknown;
  /**
   * The model a conversation resumed without one runs, as Claude Code goes back to the model the
   * conversation last ran: getSettings tells it as the model applied until setModel changes it.
   */
  conversationModel?: string;
  /** How setModel answers, but for its other controls: never, or with a refusal. */
  setModel?: 'stalls' | 'refuses';
  /** What supportedCommands answers. */
  commands?: SlashCommand[];
  /** Fails an agent that resumes a session at an entry, before it is ready. */
  refuseResumeAt?: boolean;
  /** The skills and the commands of the terminal the agent announces when it starts. */
  init?: { skills: string[]; terminal_slash_commands?: string[] };
  /** The skills and the commands of the terminal the agent announces as each turn starts. */
  announces?: { skills: string[]; terminal_slash_commands?: string[] };
  /** The permission updates a permission request suggests; a rule kept locally by default. */
  suggestions?: PermissionUpdate[];
  /**
   * Tells neither when it takes a message out of its queue nor which messages a turn took, as a
   * Claude Code that predates it.
   */
  untold?: boolean;
  /** Has no way to take a message out of its queue, as a Claude Code that predates it. */
  keepsItsQueue?: boolean;
  /**
   * Answers a withdrawal too late, the message on its way into a turn, then cancels it before the
   * turn takes it, as Claude Code does.
   */
  cancelsLate?: boolean;
  /** Lets a message of this text go before it takes it, as a session that ends does. */
  discards?: string;
  /**
   * Resumes after a crash a background task outlived: before it comes to the first message of the
   * user, it says the task stopped and runs a turn of its own that calls no model, as Claude Code
   * does, the message queued first unless the conversation holds it.
   */
  outlived?: boolean;
  /**
   * The identifiers the conversation already holds: a message given under one of them is let go,
   * said completed and never started, as Claude Code does.
   */
  holds?: string[];
}

/** How long a fake agent takes to write each word of a text it streams, in milliseconds. */
export const streamPace = 5;

/** What rewindFiles answers to a rewind by default: Claude Code tells what changed only in a preview. */
const applied: RewindFilesResult = { canRewind: true, skippedLinks: 0 };

/** What rewindFiles answers to a preview by default. */
const rewound: RewindFilesResult = {
  canRewind: true,
  filesChanged: ['src/a.ts'],
  insertions: 3,
  deletions: 1,
};

const defaultSuggestions: PermissionUpdate[] = [
  { type: 'addRules', rules: [], behavior: 'allow', destination: 'localSettings' },
];

/**
 * A fake of the SDK's query, with the transcripts of its sessions: each agent runs the session it
 * resumes, cut after resumeSessionAt, or a new one, fake-1, fake-2…, announced by a first system
 * init message when the behaviour gives one. Like the SDK, it reads the messages of the user as
 * soon as they come into a queue, from which it takes them one after the other, those of priority
 * now first: one of priority now stops the turn under way. It tells when it takes a message, and
 * its result names the messages its turn took. When it reads "steps:<n>", it runs n steps, each a
 * call of a tool that ends when the test says so, and takes the messages waiting in its queue in
 * between two of them, as Claude Code does. Otherwise it asks to run the tool named by the
 * message when it starts with "tool:" (with the request already aborted when the name ends with
 * "!", and aborted by an interrupt), or calls the tool of the hubloo server named by the message
 * when it reads "call:<name> <json input>", or emits a system message when it reads
 * "system:<subtype>:<permission mode>", or streams the text in the stream events of the API, a word
 * every few milliseconds, each with the space before it, when it reads "stream:<text>", then answers
 * with an assistant message and ends the turn with a result, an error when the turn was interrupted.
 * It fails when told "fail", dies as a signal kills it when told "killed", and stops when told
 * "exit". As Claude Code does, it fails once the messages of the user end after a turn that was
 * interrupted. An interrupt stops the turn under way; with none, it stops the next turn when
 * messages wait in its queue, as Claude Code latches it, and changes nothing otherwise.
 */
export function fakeQuery(behaviour: FakeBehaviour = {}): {
  sdk: AgentSdk;
  agent: FakeAgent;
} {
  const agent: FakeAgent = {
    options: undefined,
    received: [],
    interrupts: 0,
    modes: [],
    models: [],
    turnModels: [],
    permissions: [],
    aborts: [],
    toolResults: [],
    closes: 0,
    starts: [],
    transcripts: new Map(),
    rewinds: [],
    forks: [],
    links: new Map(),
    configDirectories: [],
    folded: [],
    withdrawn: [],
    queued: () => [],
    step: () => {},
  };
  const query: AgentSdk['query'] = ({ prompt, options }) => {
    agent.options = options;
    agent.starts.push(options);
    const sessionId = options.resume ?? options.sessionId ?? `fake-${String(agent.starts.length)}`;
    let model =
      options.model ?? (options.resume === undefined ? undefined : behaviour.conversationModel);
    // As Claude Code, it refuses to name a session it resumes, or one that exists.
    const named =
      options.sessionId !== undefined &&
      (options.resume !== undefined || agent.transcripts.has(options.sessionId));
    const transcript = agent.transcripts.get(sessionId) ?? [];
    const refused =
      named || (behaviour.refuseResumeAt === true && options.resumeSessionAt !== undefined);
    if (options.resumeSessionAt !== undefined && !refused) {
      transcript.splice(
        transcript.findIndex((entry) => entry.uuid === options.resumeSessionAt) + 1,
      );
    }
    agent.transcripts.set(sessionId, transcript);
    const record = (type: 'user' | 'assistant', uuid: string): void => {
      transcript.push({
        type,
        uuid,
        session_id: sessionId,
        message: {},
        // oxlint-disable-next-line unicorn/no-null -- the SDK marks a message of the session with null
        parent_tool_use_id: null,
        // oxlint-disable-next-line unicorn/no-null -- the SDK marks a message of the session with null
        parent_agent_id: null,
      });
    };
    let asking: AbortController | undefined;
    let turning = false;
    let interrupted = false;
    let lastFailed = false;
    /** Whether an interrupt came while no turn was under way but messages waited: as Claude Code
     * latches it, the next turn starts stopped. */
    let latched = false;
    /** Resolved when the turn under way is stopped; each turn has its own. */
    let turnStopped = Promise.withResolvers<boolean>();
    /** As Claude Code, an interrupt stops the turn under way, or the next one when messages wait
     * for it, and changes nothing when the agent has neither. */
    const stopTurn = (): void => {
      if (!turning) {
        latched ||= queue.length > 0;
        return;
      }
      interrupted = true;
      asking?.abort();
      turnStopped.resolve(true);
    };
    // The SDK reads the prompt to its end whatever the agent does with it, into the queue of the
    // agent.
    const queue: SDKUserMessage[] = [];
    let ended = false;
    let arrived: (() => void) | undefined;
    const wake = (): void => {
      const resolve = arrived;
      arrived = undefined;
      resolve?.();
    };
    void (async () => {
      if (behaviour.readsLate === true) {
        await new Promise((resolve) => setTimeout(resolve, 5));
      }
      for await (const message of prompt) {
        queue.push(message);
        if (message.priority === 'now') {
          stopForNow();
        }
        wake();
      }
      ended = true;
      wake();
    })();
    agent.queued = () => queue.map((message) => message.uuid ?? '');
    /** The messages a withdrawal came too late for, which go once the agent comes to them. */
    const cancelling = new Set<string>();
    /** How the agent lets a message go as it comes to it, undefined when it takes it. */
    const letGo = (message: SDKUserMessage): string | undefined => {
      if (cancelling.delete(message.uuid ?? '')) {
        return 'cancelled';
      }
      if (behaviour.holds?.includes(message.uuid ?? '') === true) {
        return 'completed';
      }
      const text = typeof message.message.content === 'string' ? message.message.content : '';
      return text === behaviour.discards ? 'discarded' : undefined;
    };
    let outlived = behaviour.outlived === true;
    /** The turn of its own a resumed agent runs for a background task it outlived. */
    function* ownTurn(message: SDKUserMessage): Generator<SDKMessage, void> {
      outlived = false;
      yield {
        type: 'system',
        subtype: 'task_notification',
        task_id: 'bash_7',
        status: 'stopped',
        reason: 'worker_restart',
        session_id: sessionId,
      } as unknown as SDKMessage;
      if (behaviour.holds?.includes(message.uuid ?? '') !== true) {
        yield* lifecycle(message.uuid, 'queued');
      }
      yield { type: 'system', subtype: 'init', session_id: sessionId } as unknown as SDKMessage;
      yield {
        type: 'result',
        subtype: 'success',
        is_error: false,
        num_turns: 0,
        duration_ms: 31,
        origin: { kind: 'task-notification' },
        session_id: sessionId,
      } as unknown as SDKMessage;
    }
    let gate = Promise.withResolvers<boolean>();
    agent.step = () => {
      gate.resolve(true);
    };
    /** The next message the agent takes, those of priority now first; none once the prompt ends. */
    async function next(): Promise<SDKUserMessage | undefined> {
      for (;;) {
        const now = queue.findIndex((message) => message.priority === 'now');
        const [taken] = queue.splice(Math.max(now, 0), 1);
        if (taken !== undefined) {
          return taken;
        }
        if (ended) {
          return undefined;
        }
        await new Promise<void>((resolve) => {
          arrived = resolve;
        });
      }
    }
    const lifecycle = (uuid: string | undefined, state: string): SDKMessage[] =>
      behaviour.untold === true
        ? []
        : [
            {
              type: 'command_lifecycle',
              command_uuid: uuid,
              state,
              session_id: sessionId,
            } as unknown as SDKMessage,
          ];
    const result = (stamped: string[], failed: boolean, extra: object = {}): SDKMessage =>
      ({
        type: 'result',
        subtype: failed ? 'error_during_execution' : 'success',
        is_error: failed,
        session_id: sessionId,
        ...(behaviour.untold === true
          ? {}
          : { user_message_uuid: stamped[0], user_message_uuids: stamped }),
        ...extra,
      }) as unknown as SDKMessage;
    async function* run(): AsyncGenerator<SDKMessage, void> {
      if (refused) {
        throw new Error('resume refused');
      }
      if (behaviour.init !== undefined) {
        yield {
          type: 'system',
          subtype: 'init',
          session_id: sessionId,
          ...behaviour.init,
        } as unknown as SDKMessage;
      }
      for (let message = await next(); message !== undefined; message = await next()) {
        if (outlived) {
          yield* ownTurn(message);
        }
        const gone = letGo(message);
        if (gone !== undefined) {
          yield* lifecycle(message.uuid, gone);
          continue;
        }
        turning = true;
        turnStopped = Promise.withResolvers<boolean>();
        agent.received.push(message);
        agent.turnModels.push(model);
        yield* lifecycle(message.uuid, 'started');
        const stamped = [message.uuid ?? ''];
        if (latched) {
          // The turn an interrupt was latched for starts stopped: the message is kept, unanswered.
          latched = false;
          record('user', message.uuid ?? '');
          lastFailed = true;
          turning = false;
          yield result(stamped, true);
          continue;
        }
        if (behaviour.announces !== undefined) {
          yield {
            type: 'system',
            subtype: 'init',
            session_id: sessionId,
            ...behaviour.announces,
          } as unknown as SDKMessage;
        }
        record('user', message.uuid ?? '');
        const text = typeof message.message.content === 'string' ? message.message.content : '';
        if (text.startsWith('steps:')) {
          for (let step = 1; step <= Number(text.slice('steps:'.length)); step++) {
            const call = `${sessionId}-a${String(transcript.length)}`;
            record('assistant', call);
            yield {
              type: 'assistant',
              uuid: call,
              session_id: sessionId,
              message: {
                content: [{ type: 'tool_use', id: `toolu_${String(step)}`, name: 'Bash' }],
              },
            } as unknown as SDKMessage;
            const stopped = await Promise.race([
              gate.promise.then(() => false),
              turnStopped.promise,
              closed,
            ]);
            gate = Promise.withResolvers<boolean>();
            if (stopped) {
              break;
            }
            // As Claude Code, it takes the messages waiting in its queue in between two steps.
            for (const folded of queue.splice(0)) {
              const gone = letGo(folded);
              if (gone !== undefined) {
                yield* lifecycle(folded.uuid, gone);
                continue;
              }
              agent.received.push(folded);
              agent.folded.push(folded.uuid ?? '');
              stamped.push(folded.uuid ?? '');
              record('user', folded.uuid ?? '');
              yield* lifecycle(folded.uuid, 'started');
            }
          }
        }
        if (text === 'fail' || text === behaviour.failsOn) {
          throw new Error('the agent failed');
        }
        if (text === 'killed') {
          // The error of the SDK for a Claude Code a signal ended.
          throw Object.assign(new Error('Claude Code process terminated by signal SIGKILL'), {
            errorClass: 'process_killed_by_signal',
            signal: 'SIGKILL',
          });
        }
        if (text === behaviour.stallsOn) {
          await closed;
          return;
        }
        if (text === behaviour.worksOn) {
          await Promise.race([turnStopped.promise, closed]);
        }
        if (text === 'exit') {
          return;
        }
        if (text.startsWith('tool:') && options.canUseTool !== undefined) {
          const abort = new AbortController();
          agent.aborts.push(abort);
          const toolName = text.slice('tool:'.length);
          if (toolName.endsWith('!')) {
            abort.abort();
          }
          asking = abort;
          const result = await options.canUseTool(
            toolName,
            { command: 'ls' },
            {
              signal: abort.signal,
              toolUseID: 'toolu_1',
              requestId: 'req_1',
              suggestions: behaviour.suggestions ?? defaultSuggestions,
            },
          );
          asking = undefined;
          if (result !== null) {
            agent.permissions.push(result);
          }
        }
        if (text.startsWith('call:')) {
          agent.toolResults.push(await callTool(options, text.slice('call:'.length)));
        }
        if (text === 'limits') {
          // As Claude Code sends it: the use of each window in unifiedWindows, which the typings
          // of the SDK leave out.
          yield {
            type: 'rate_limit_event',
            rate_limit_info: {
              status: 'allowed',
              resetsAt: 1_796_137_200,
              rateLimitType: 'seven_day',
              unifiedWindows: { seven_day: { utilization: 0.3757, resetsAt: 1_796_137_200 } },
            },
            session_id: sessionId,
          } as unknown as SDKMessage;
        }
        if (text.startsWith('system:')) {
          const [subtype, permissionMode] = text.slice('system:'.length).split(':');
          yield { type: 'system', subtype, permissionMode } as unknown as SDKMessage;
        }
        if (text.startsWith('stream:')) {
          // As Claude Code does with partial messages: the events of the API, then the message whole.
          const event = (streamed: Record<string, unknown>): SDKMessage =>
            ({
              type: 'stream_event',
              event: streamed,
              // oxlint-disable-next-line unicorn/no-null -- the SDK marks the main agent with null
              parent_tool_use_id: null,
              session_id: sessionId,
            }) as unknown as SDKMessage;
          yield event({ type: 'message_start', message: { id: 'msg_stream', content: [] } });
          yield event({ type: 'content_block_start', index: 0, content_block: { type: 'text' } });
          for (const word of text.slice('stream:'.length).split(/(?= )/)) {
            await new Promise((resolve) => setTimeout(resolve, streamPace));
            yield event({
              type: 'content_block_delta',
              index: 0,
              delta: { type: 'text_delta', text: word },
            });
          }
          yield event({ type: 'content_block_stop', index: 0 });
          yield event({ type: 'message_stop' });
        }
        if (text === 'unreachable') {
          // As Claude Code does when the API cannot be reached: it retries, then gives up with a
          // message it writes itself, and a result in error.
          for (const attempt of [1, 2]) {
            yield {
              type: 'system',
              subtype: 'api_retry',
              attempt,
              max_retries: 10,
              retry_delay_ms: 500,
              // oxlint-disable-next-line unicorn/no-null -- no response came, the SDK says null
              error_status: null,
              error: 'unknown',
              session_id: sessionId,
            } as unknown as SDKMessage;
          }
          yield {
            type: 'assistant',
            uuid: `${sessionId}-e${String(transcript.length)}`,
            session_id: sessionId,
            error: 'unknown',
            message: {
              model: '<synthetic>',
              content: [{ type: 'text', text: 'API Error: Connection refused' }],
            },
          } as unknown as SDKMessage;
          turning = false;
          yield result(stamped, false, { is_error: true });
          continue;
        }
        const uuid = `${sessionId}-a${String(transcript.length)}`;
        record('assistant', uuid);
        yield {
          type: 'assistant',
          uuid,
          session_id: sessionId,
          message: { content: [{ type: 'text', text: `echo ${text}` }] },
        } as unknown as SDKMessage;
        lastFailed = interrupted;
        interrupted = false;
        turning = false;
        yield result(stamped, lastFailed);
      }
      if (lastFailed || behaviour.exitsWithError === true) {
        throw new Error('Claude Code process exited with code 1');
      }
      if (behaviour.lingers === true) {
        await closed;
      }
    }
    /** As Claude Code, it stops the turn under way for a message of priority now. */
    function stopForNow(): void {
      if (turning) {
        stopTurn();
      }
    }
    const { promise: closed, resolve: close } = Promise.withResolvers<boolean>();
    const generator = run();
    return Object.assign(generator, {
      // As Claude Code, the messages waiting in its queue come after the turn it stops, unless the
      // interrupt takes them out.
      interrupt: async (stopping?: { cancelQueued?: boolean }) => {
        agent.interrupts += 1;
        await control(behaviour);
        stopTurn();
        if (stopping?.cancelQueued !== true) {
          return { still_queued: agent.queued() };
        }
        const cancelled = queue.splice(0).map((message) => message.uuid ?? '');
        agent.withdrawn.push(...cancelled);
        return { still_queued: [], cancelled };
      },
      ...(behaviour.keepsItsQueue === true
        ? {}
        : {
            cancelAsyncMessage: async (uuid: string) => {
              await control(behaviour);
              const index = queue.findIndex((message) => message.uuid === uuid);
              if (index === -1) {
                return false;
              }
              if (behaviour.cancelsLate === true) {
                cancelling.add(uuid);
                return false;
              }
              queue.splice(index, 1);
              agent.withdrawn.push(uuid);
              return true;
            },
          }),
      initializationResult: async () => {
        // The answer comes after the messages the agent emits as it starts, such as init.
        await new Promise((resolve) => setTimeout(resolve, 1));
        if (refused) {
          throw new Error('resume refused');
        }
        return {};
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
      setModel: async (next?: string) => {
        agent.models.push(next);
        await control(behaviour);
        if (behaviour.setModel === 'stalls') {
          await new Promise(() => {});
        }
        if (behaviour.setModel === 'refuses') {
          throw new Error('the agent refused the model');
        }
        model = next;
      },
      supportedModels: async () => {
        await control(behaviour);
        return behaviour.models ?? [];
      },
      ...(behaviour.settings === undefined
        ? {}
        : {
            getSettings: async () => {
              await control(behaviour);
              if (behaviour.settings === 'stalls') {
                await new Promise(() => {});
              }
              if (behaviour.settings === 'refused') {
                throw new Error('the agent refused to give its settings');
              }
              return applying(behaviour.settings, model, behaviour.conversationModel);
            },
          }),
      supportedCommands: async () => {
        await control(behaviour);
        return behaviour.commands ?? [];
      },
      rewindFiles: async (userMessageId: string, options?: { dryRun?: boolean }) => {
        await control(behaviour);
        if (options?.dryRun === true) {
          return behaviour.rewind ?? rewound;
        }
        agent.rewinds.push(userMessageId);
        return behaviour.applied ?? applied;
      },
    }) as unknown as Query;
  };
  const getSessionMessages: AgentSdk['getSessionMessages'] = async (sessionId) => {
    await Promise.resolve();
    return [...(agent.transcripts.get(sessionId) ?? [])];
  };
  // As Claude Code, a fork copies the entries up to the message given under new identifiers, and
  // keeps the original of each in its fork link.
  const forkSession: AgentSdk['forkSession'] = async (sessionId, options) => {
    await Promise.resolve();
    agent.forks.push({ sessionId, upToMessageId: options?.upToMessageId, dir: options?.dir });
    let forkId = `fork-of-${sessionId}`;
    if (agent.transcripts.has(forkId)) {
      forkId = `${forkId}-${String(agent.forks.length)}`;
    }
    const source = agent.transcripts.get(sessionId) ?? [];
    const end = source.findIndex((entry) => entry.uuid === options?.upToMessageId);
    const links = new Map<string, ForkLink>();
    const copied = source.slice(0, end + 1).map((entry, index) => {
      const uuid = `${forkId}-c${String(index)}`;
      links.set(uuid, { sessionId, messageUuid: entry.uuid });
      return { ...entry, uuid, session_id: forkId };
    });
    agent.transcripts.set(forkId, copied);
    agent.links.set(forkId, links);
    return { sessionId: forkId };
  };
  const forkLinks: AgentSdk['forkLinks'] = async (sessionId, configDirectory) => {
    await Promise.resolve();
    agent.configDirectories.push(configDirectory);
    return new Map(agent.links.get(sessionId));
  };
  return { sdk: { query, getSessionMessages, forkSession, forkLinks }, agent };
}

/**
 * The settings getSettings tells: those of the behaviour, with the model the agent runs as the
 * model applied once a behaviour that restores the model of a conversation is given.
 */
function applying(
  settings: unknown,
  model: string | undefined,
  conversationModel: string | undefined,
): unknown {
  if (conversationModel === undefined || typeof settings !== 'object' || settings === null) {
    return settings;
  }
  const told = settings as { applied?: Record<string, unknown> };
  return { ...told, applied: { ...told.applied, model: model ?? '' } };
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
