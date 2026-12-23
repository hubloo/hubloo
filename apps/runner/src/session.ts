import { Buffer } from 'node:buffer';
import { randomUUID } from 'node:crypto';
import { homedir } from 'node:os';
import path from 'node:path';
import process from 'node:process';

import type {
  CanUseTool,
  EffortLevel,
  forkSession,
  getSessionMessages,
  HookCallback,
  HookCallbackMatcher,
  HookEvent,
  ModelInfo,
  Options,
  PermissionMode,
  PermissionResult,
  PermissionUpdate,
  Query,
  SDKMessage,
  SDKResultMessage,
  SDKSystemMessage,
  SDKUserMessage,
  Settings,
  SlashCommand,
} from '@anthropic-ai/claude-agent-sdk';
import { create, type MessageInitShape } from '@bufbuild/protobuf';

import { editsUnder } from './folders.js';
import {
  type Event,
  type ModelInfoSchema,
  EventSchema,
  type Fork,
  type IdleCompactionSchema,
  type PermissionDecision,
  ReplySchema,
  type Rewind,
  RewindMode,
  type RewoundSchema,
  type Send,
  type SlashCommandSchema,
  type Start,
  StartSchema,
  type ToolResult,
  type Withdraw,
} from './gen/hubloo/runner/v1/runner_pb.js';
import { colonyGuard } from './guard.js';
import { Inbox } from './inbox.js';
import { plugServers, plugSettings } from './plug.js';
import { AgentTools, defaultToolTimeout, qualifiedToolName } from './tools.js';
import type { ForkLink, ForkLinkReader } from './transcripts.js';
import { claudeCodeVersion, runnerVersion } from './version.js';

/** Starts the agent: the query of the SDK, or a fake of it in the tests. */
export type QueryFunction = (parameters: {
  prompt: AsyncIterable<SDKUserMessage>;
  options: Options;
}) => Query;

/** The functions of the SDK the session calls: the real ones, or fakes of them in the tests. */
export interface AgentSdk {
  /** Starts the agent. */
  query: QueryFunction;
  /** Reads the messages of a session of the agent, in the order of its conversation. */
  getSessionMessages: typeof getSessionMessages;
  /** Copies a session of the agent into a new one. */
  forkSession: typeof forkSession;
  /** Reads where the entries a fork copied into a session come from. */
  forkLinks: ForkLinkReader;
}

/** How many forks back a message of the user is looked for. */
const maxForkDepth = 32;

/** The result a Reply carries. */
type ReplyResult = NonNullable<MessageInitShape<typeof ReplySchema>['result']>;

/** A request that failed after doing part of its work: done says what. */
class PartlyDone extends Error {
  constructor(
    message: string,
    readonly done: ReplyResult,
  ) {
    super(message);
  }
}

const efforts = new Set<string>(['low', 'medium', 'high', 'xhigh', 'max']);
const modes = new Set<string>(['default', 'acceptEdits', 'bypassPermissions', 'plan', 'auto']);

const cancelled: PermissionResult = { behavior: 'deny', message: 'cancelled by the agent' };

const stopped: PermissionResult = {
  behavior: 'deny',
  message: 'the session stopped',
  interrupt: true,
};

/** How long the session waits on the agent and the service, in milliseconds. */
export interface SessionTiming {
  /** How long a call of a tool of the service waits for its answer. */
  toolTimeout?: number;
  /** How long the agent may take to stop once the service is gone, before it is closed. */
  closeGrace?: number;
  /** How long an agent aside may take to announce the skills and the commands of the terminal. */
  announceTimeout?: number;
  /** How long the agent may take to tell the settings it applies, before the menu goes without. */
  settingsTimeout?: number;
  /**
   * How long an agent resuming its conversation may take to tell its settings, then to take the
   * model of the machine, each, before it goes on with the model it resumed.
   */
  followTimeout?: number;
  /**
   * How long a withdrawal the agent answered too late for waits for the message to leave its
   * queue, which the agent may still cancel before it takes it.
   */
  withdrawTimeout?: number;
  /**
   * How long a stop or a send now waits for the agent to have the messages given before it, before
   * it goes on without.
   */
  deliveryTimeout?: number;
  /** How long a send now waits for the agent to put the message in its queue, as it checks it. */
  queueTimeout?: number;
  /**
   * How long a send now waits for a command or a sub-agent the turn under way called to run as a
   * task, which it moves to the background, before it stops the turn instead.
   */
  taskTimeout?: number;
}

const defaultCloseGrace = 5000;
const defaultAnnounceTimeout = 30_000;
const defaultSettingsTimeout = 2000;
const defaultFollowTimeout = 10_000;
const defaultWithdrawTimeout = 5000;
// Above the two waits of an agent that takes the model of the settings as it resumes.
const defaultDeliveryTimeout = 2 * defaultFollowTimeout + 5000;
const defaultQueueTimeout = 5000;
// Claude Code tells a command runs as a task a few seconds after its call, once it checked it and
// started its shell, and near ten for the first command of a session, which prepares that shell.
const defaultTaskTimeout = 15_000;

/**
 * The tools whose calls Claude Code runs as tasks it can move to the background, as its Ctrl+B
 * does: commands and sub-agents.
 */
const taskTools = new Set(['Bash', 'PowerShell', 'Agent', 'Task']);

/**
 * How long after the agent asks the model with a message it took into a turn under way a stop that
 * crosses it has the agent put the message back in its queue, rather than lose it with the turn:
 * the most Claude Code takes. It puts it back only until the model begins to answer it.
 */
const requeueWindow = 10_000;

/** How many messages of the turn under way a stop names, at most, as Claude Code reads them. */
const maxNamed = 8;

/** The model the agent takes for the default of the account, as a new agent given none runs. */
const accountDefaultModel = 'default';

/**
 * Writes a line on the stderr of the runner: the service logs how many lines and bytes it wrote,
 * never their text, which it keeps only in the file of HUBLOO_DEBUG_RUNNER.
 */
function logToStderr(line: string): void {
  process.stderr.write(`${line}\n`);
}

/**
 * Reads the settings.json of Claude Code the user wrote in the app. The errors never quote it,
 * since it may hold secrets.
 */
function claudeSettings(json: string): Settings {
  let settings: unknown;
  try {
    settings = JSON.parse(json);
  } catch {
    throw new Error('the Claude Code settings are not valid JSON');
  }
  if (typeof settings !== 'object' || settings === null || Array.isArray(settings)) {
    throw new Error('the Claude Code settings are not a JSON object');
  }
  return settings as Settings;
}

/** A rewind of the conversation waiting for the agent that takes over. */
interface Restart {
  /** The entry the new agent resumes the session at; a new session when undefined. */
  at: string | undefined;
  /** Settles once the new agent is ready, or failed before. */
  ready: PromiseWithResolvers<boolean>;
}

const unreadable: PermissionResult = {
  behavior: 'deny',
  message: 'the answer of the user could not be read',
};

/** Reads the JSON of a decision: undefined when it is not JSON. */
function parseJson(json: string): unknown {
  try {
    return JSON.parse(json);
  } catch {
    return undefined;
  }
}

function isObject(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

const destinations = new Set<string>([
  'userSettings',
  'projectSettings',
  'localSettings',
  'session',
  'cliArg',
]);
const behaviours = new Set<string>(['allow', 'deny', 'ask']);

const isString = (value: unknown): value is string => typeof value === 'string';

/** Whether value is a rule of a permission update: a tool, and the content it is limited to. */
function isRule(value: unknown): boolean {
  return (
    isObject(value) &&
    isString(value['toolName']) &&
    (value['ruleContent'] === undefined || isString(value['ruleContent']))
  );
}

/** Whether value is a PermissionUpdate of the SDK, with every field its type requires. */
function isPermissionUpdate(value: unknown): value is PermissionUpdate {
  if (
    !isObject(value) ||
    !isString(value['destination']) ||
    !destinations.has(value['destination'])
  ) {
    return false;
  }
  switch (value['type']) {
    case 'addRules':
    case 'replaceRules':
    case 'removeRules': {
      const rules = value['rules'];
      const behavior = value['behavior'];
      return (
        Array.isArray(rules) &&
        rules.every((rule) => isRule(rule)) &&
        isString(behavior) &&
        behaviours.has(behavior)
      );
    }
    case 'setMode': {
      const mode = value['mode'];
      return isString(mode) && modes.has(mode);
    }
    case 'addDirectories':
    case 'removeDirectories': {
      const directories = value['directories'];
      return Array.isArray(directories) && directories.every((directory) => isString(directory));
    }
    default: {
      return false;
    }
  }
}

/** Reads the permission updates of a decision, or undefined when they are not an array of them. */
function permissionUpdates(json: string): PermissionUpdate[] | undefined {
  const updates = parseJson(json);
  return Array.isArray(updates) && updates.every((update) => isPermissionUpdate(update))
    ? updates
    : undefined;
}

/**
 * The result a decision gives the agent: an allowed tool runs with the input and the permission
 * updates of the decision, or with the suggestions of the request when it is allowed always. A
 * decision whose input or updates cannot be read refuses the tool, rather than run it with an
 * input or keep rules the user did not choose.
 */
function permissionResult(
  decision: PermissionDecision,
  suggestions: PermissionUpdate[],
): PermissionResult {
  if (!decision.allow) {
    return { behavior: 'deny', message: decision.message || 'refused by the user' };
  }
  const result: PermissionResult = { behavior: 'allow' };
  if (decision.updatedInputJson !== '') {
    const input = parseJson(decision.updatedInputJson);
    if (!isObject(input)) {
      return unreadable;
    }
    result.updatedInput = input;
  }
  if (decision.updatedPermissionsJson !== '') {
    const updates = permissionUpdates(decision.updatedPermissionsJson);
    if (updates === undefined) {
      return unreadable;
    }
    result.updatedPermissions = updates;
  } else if (decision.always) {
    result.updatedPermissions = suggestions;
  }
  return result;
}

/** The content of a message of the user: a text, or blocks. */
type UserContent = SDKUserMessage['message']['content'];

/** A block of the content of a message of the user. */
type UserBlock = Exclude<UserContent, string>[number];

/** The media types of an image the agent reads in base64. */
type ImageMediaType = Extract<
  Extract<UserBlock, { type: 'image' }>['source'],
  { type: 'base64' }
>['media_type'];

/**
 * Returns the content of a message of the user: its text alone, or its images, which the agent
 * reads before the text, then its text when it has one. The service checked the images: their
 * media types are those the agent reads.
 */
function contentOf(send: Send): UserContent {
  if (send.images.length === 0) {
    return send.text;
  }
  const blocks: UserBlock[] = send.images.map((image) => ({
    type: 'image',
    source: {
      type: 'base64',
      media_type: image.mediaType as ImageMediaType,
      data: Buffer.from(image.data).toString('base64'),
    },
  }));
  if (send.text !== '') {
    blocks.push({ type: 'text', text: send.text });
  }
  return blocks;
}

/** A permission request waiting for the decision of the user. */
interface PendingRequest {
  resolve: (result: PermissionResult) => void;
  suggestions: PermissionUpdate[];
}

/**
 * One agent session: it starts the agent with the settings of Start, gives it the messages of the
 * user, relays every message it emits, asks the service whether a tool may run and has the service
 * run its own tools.
 *
 * The messages of the user are given to the agent as they come, even while it works: Claude Code
 * queues those it gets during a turn and takes each in between two of its steps, so the model reads
 * it before it goes on, or in a turn of its own once the turn ends. Either way each stays an entry
 * of its own in the conversation, which a rewind or a fork can name. A message waiting in the queue
 * of the agent can be withdrawn until the agent takes it.
 */
export class AgentSession {
  private readonly pending = new Map<string, PendingRequest>();
  private readonly tools: AgentTools;
  private readonly closeGrace: number;
  private readonly announceTimeout: number;
  private readonly settingsTimeout: number;
  private readonly followTimeout: number;
  private readonly withdrawTimeout: number;
  private readonly deliveryTimeout: number;
  private readonly queueTimeout: number;
  private readonly taskTimeout: number;
  /** What the running agent reads; each agent reads its own, which it may wait on once over. */
  private inbox = new Inbox<SDKUserMessage>();
  /** The messages of the user held while the agent cannot take them: a rewind, a model being set. */
  private readonly held: SDKUserMessage[] = [];
  /** How many of the messages held, at their head, were sent now: they keep the order they came in. */
  private heldNow = 0;
  /** The messages given to the agent that it has not taken yet: they wait in its queue. */
  private waiting: SDKUserMessage[] = [];
  /** Whether the agent works on a turn, from the message that starts it to its result. */
  private working = false;
  /**
   * The message that opened the turn under way, until the agent takes it: one that leaves the queue
   * before leaves the agent working on nothing, and no result ends its turn.
   */
  private opener: string | undefined;
  /** Whether the agent tells when it takes each message of its queue. */
  private tellsTaking = false;
  /** The messages of the queue the user asked to take back, by identifier, until they leave it. */
  private readonly asked = new Set<string>();
  /** What a withdrawal waits on: the state a message of the queue leaves it in, by identifier. */
  private readonly leaving = new Map<string, (state: string) => void>();
  /** The messages the agent took into a turn, its own or the one under way, by identifier. */
  private readonly took = new Set<string>();
  /**
   * The messages the agent took into the turn under way, the one that opened it first, and the
   * messages of the turn before, which a stop names once a turn ended and the agent has not said
   * it took the next message yet.
   */
  private current: SDKUserMessage[] = [];
  private previous: string[] = [];
  /** How many stops and send nows wait for the agent to have the messages given before them. */
  private stopsWaiting = 0;
  /** The messages sent while a stop or a send now waits: they come after it. */
  private readonly behind: SDKUserMessage[] = [];
  /** Whether the agent tells when it puts a message in its queue. */
  private tellsQueueing = false;
  /** The messages waiting that the agent said it put in its queue, by identifier. */
  private readonly inQueue = new Set<string>();
  /** What a send now waits on: the message in the queue of the agent, or gone from it. */
  private readonly queueing = new Map<string, PromiseWithResolvers<boolean>>();
  /** The capabilities the agent told as it started, such as interrupt_send_now_v1. */
  private capabilities = new Set<string>();
  /** The calls of tools of the turn under way that have no result yet: their tool, by tool_use. */
  private readonly calls = new Map<string, string>();
  /** The calls of the turn under way running as tasks in the foreground: the turn waits on them. */
  private readonly foreground = new Set<string>();
  /** The calls that wait for the user to allow their tool, which runs no task meanwhile. */
  private readonly asking = new Set<string>();
  /** The calls a send now moves or moved to the background, until their result. */
  private readonly moved = new Set<string>();
  /** The messages sent now while they waited behind a stop or a send now, by identifier. */
  private readonly nowBehind: string[] = [];
  /** What a send now waiting for a call to run as a task wakes on: anything the agent tells. */
  private told = Promise.withResolvers<boolean>();
  /** Whether the runner itself takes every message out of the queue, as a rewind or an end does. */
  private emptyingQueue = false;
  /** The work of the agent on the messages given, until it has taken them all and ended its turn. */
  private turn: PromiseWithResolvers<boolean> | undefined;
  private agent: Query | undefined;
  private start: Start = create(StartSchema);
  private running: Promise<void> | undefined;
  /** Whether a rewind is under way: no message is given to the agent meanwhile. */
  private rewinding = false;
  /** The rewind of the conversation the next agent takes over for, once the running one stops. */
  private restart: Restart | undefined;
  /** The rewind whose agent runs but is not ready yet. */
  private starting: Restart | undefined;
  /** Whether the next agent resumes the session as it is, after one that failed to take over. */
  private resumePlainly = false;
  /** The identifier of the session of the agent, empty until it says it, or Start resumes one. */
  private sessionId = '';
  /** The model asked for since the agent started, undefined when unchanged. */
  private model: string | undefined;
  /**
   * The agent being set to the model of the settings as it resumes a conversation for a session
   * that names none, until it is: it takes no message and tells no model meanwhile.
   */
  private following: Promise<void> | undefined;
  /** What the agent announced as its turn started; undefined until it did. */
  private announced: Announced | undefined;
  /** The agent aside asked what the agent announces, while it answers. */
  private announcing: Promise<Announced> | undefined;
  /** Whether the last turn of the agent ended as an interrupted one. */
  private interruptedLast = false;
  private stopped = false;
  /** Whether the service let go of the session: the messages held stay with it. */
  private ending = false;
  private exited = false;
  private mode = 'default';
  private requests = 0;
  /** The qualified names of the tools of the service allowed without asking. */
  private serviceTools = new Set<string>();

  constructor(
    private readonly sdk: AgentSdk,
    private readonly emit: (event: Event) => void,
    private readonly environment: Record<string, string | undefined>,
    timing: SessionTiming = {},
    /** Writes a line on the stderr of the runner, never a prompt nor what the agent says. */
    private readonly log: (line: string) => void = logToStderr,
  ) {
    this.tools = new AgentTools(emit, timing.toolTimeout ?? defaultToolTimeout);
    this.closeGrace = timing.closeGrace ?? defaultCloseGrace;
    this.announceTimeout = timing.announceTimeout ?? defaultAnnounceTimeout;
    this.settingsTimeout = timing.settingsTimeout ?? defaultSettingsTimeout;
    this.followTimeout = timing.followTimeout ?? defaultFollowTimeout;
    this.withdrawTimeout = timing.withdrawTimeout ?? defaultWithdrawTimeout;
    this.deliveryTimeout = timing.deliveryTimeout ?? defaultDeliveryTimeout;
    this.queueTimeout = timing.queueTimeout ?? defaultQueueTimeout;
    this.taskTimeout = timing.taskTimeout ?? defaultTaskTimeout;
  }

  /** Starts the agent once and relays its messages until it stops. */
  async run(start: Start): Promise<void> {
    this.running ??= this.drive(start);
    return this.running;
  }

  private async drive(start: Start): Promise<void> {
    this.emit(
      create(EventSchema, {
        event: { case: 'ready', value: { runnerVersion, claudeCodeVersion } },
      }),
    );
    try {
      let options: Options | undefined = this.options(start);
      this.start = start;
      this.sessionId = start.resume;
      // A rewind of the conversation ends the agent and resumes its session at another message:
      // one agent after the other, until none is asked for.
      while (options !== undefined) {
        await this.runAgent(options);
        options = this.nextOptions();
      }
      this.exit('done', '');
    } catch (error: unknown) {
      const why = error instanceof Error ? error.message : String(error);
      const killed = killedBySignal(error);
      // A stop asked for ends as stopped, even when the agent fails on its way out, as Claude Code
      // does when its input ends after a turn that failed; why it failed still goes with it.
      if (this.stopped && this.agent !== undefined) {
        this.exit('stopped', why, killed);
        return;
      }
      this.exit('failed', why, killed);
    }
  }

  /**
   * Runs one agent until it stops. One taking over for a rewind is ready once it answers its
   * initialization or says init; failing before, it fails the rewind, not the session.
   */
  private async runAgent(options: Options): Promise<void> {
    const inbox = this.inbox;
    const agent = this.sdk.query({ prompt: inbox, options });
    this.agent = agent;
    // What the agent before told of itself holds for it alone: this one tells its own.
    this.tellsQueueing = false;
    this.capabilities = new Set();
    void this.tellIdleCompaction(agent, options.env ?? {});
    if (options.resume !== undefined && options.model === undefined) {
      const following: Promise<void> = this.followSettings(agent).finally(() => {
        if (this.following === following) {
          this.following = undefined;
          this.release();
        }
      });
      this.following = following;
    }
    const starting = this.starting;
    if (starting !== undefined) {
      agent.initializationResult().then(
        () => {
          this.ready(starting);
        },
        () => {
          // The failure ends the agent too, which the loop below reports.
        },
      );
    }
    try {
      for await (const message of agent) {
        this.relay(message);
      }
      this.notReady(new Error('the agent stopped before it was ready'));
    } catch (error: unknown) {
      if (this.starting === undefined) {
        // Claude Code exits with an error once its input ends after a turn that was interrupted,
        // as a rewind or a stop does: having handled all it was given, the agent ended well.
        if (inbox.hasEnded && this.turn === undefined && this.interruptedLast) {
          return;
        }
        throw error;
      }
      this.notReady(error);
    } finally {
      // A turn the agent never ended will not end any more, nor will it take what waits in its
      // queue: an agent that takes over is given it again.
      this.held.splice(this.heldNow, 0, ...this.waiting);
      this.waiting = [];
      this.asked.clear();
      this.inQueue.clear();
      this.settleQueueing();
      this.calls.clear();
      this.foreground.clear();
      this.asking.clear();
      this.moved.clear();
      this.current = [];
      this.previous = [];
      this.working = false;
      this.opener = undefined;
      this.endTurn();
    }
  }

  /**
   * Sets an agent that resumes a conversation for a session naming no model to the model a new
   * agent of the machine runs: Claude Code resumes a conversation with the model it last ran, which
   * may be one the session named since and names no more. A model the environment names goes
   * first, which Claude Code reads as it resumes too; else the model the settings name; else the
   * default of the account. An agent that tells no settings, or tells them or takes the model too
   * late, goes on with the model it resumed.
   */
  private async followSettings(agent: Query): Promise<void> {
    if (({ ...this.environment, ...this.start.env }['ANTHROPIC_MODEL'] ?? '') !== '') {
      return;
    }
    const settings = await within(settingsOf(agent), this.followTimeout);
    if (settings === late) {
      this.log(
        `the resumed agent told no settings within ${String(this.followTimeout)} ms: it keeps the model it resumed`,
      );
      return;
    }
    if (settings === undefined) {
      return;
    }
    const effective = isRecord(settings['effective']) ? settings['effective'] : {};
    const model = text(effective['model']) || accountDefaultModel;
    const set = await within(
      agent.setModel(model).then(
        () => true,
        () => false,
      ),
      this.followTimeout,
    );
    if (set === late) {
      this.log(
        `the resumed agent took no model within ${String(this.followTimeout)} ms: it keeps the model it resumed`,
      );
    } else if (!set) {
      this.log('the resumed agent refused the model of the machine: it keeps the model it resumed');
    }
  }

  /**
   * Tells the service whether the settings and the environment of the agent let it compact the
   * conversation while the agent is idle, once the agent told its settings: Claude Code does it
   * itself in a terminal, never under the SDK. An agent that tells no settings, or one another
   * took over from meanwhile, tells nothing, and the service never compacts it while idle.
   */
  private async tellIdleCompaction(
    agent: Query,
    environment: Record<string, string | undefined>,
  ): Promise<void> {
    const settings = await settingsOf(agent);
    if (settings === undefined || this.agent !== agent || this.exited) {
      return;
    }
    this.emit(
      create(EventSchema, {
        event: { case: 'idleCompaction', value: idleCompaction(settings, environment) },
      }),
    );
  }

  /** The options of the agent that comes next, undefined when none does. */
  private nextOptions(): Options | undefined {
    if (this.stopped) {
      this.restart?.ready.reject(new Error('the session stopped'));
      this.restart = undefined;
      return undefined;
    }
    if (this.resumePlainly) {
      this.resumePlainly = false;
      // The failed agent may still wait on its inbox: what it took would be lost.
      this.inbox.end();
      this.inbox = new Inbox();
      return this.agentOptions(this.sessionId === '' ? undefined : { resume: this.sessionId });
    }
    const restart = this.restart;
    this.restart = undefined;
    if (restart === undefined) {
      return undefined;
    }
    this.starting = restart;
    return this.agentOptions(
      restart.at === undefined ? undefined : { resume: this.sessionId, at: restart.at },
    );
  }

  /**
   * The options of an agent that takes over, built as it starts: with the mode and the model then
   * in effect, resuming the session at an entry, or as it is, or a new session.
   */
  private agentOptions(resume?: { resume: string; at?: string }): Options {
    const mode = this.mode;
    const options = this.options(this.start);
    this.mode = mode;
    options.permissionMode = mode as PermissionMode;
    if (this.model === '') {
      delete options.model;
    } else if (this.model !== undefined) {
      options.model = this.model;
    }
    // The session the service named exists once the first agent ran: one that takes over resumes
    // it, or starts a new one the agent names.
    delete options.sessionId;
    delete options.resume;
    if (resume !== undefined) {
      options.resume = resume.resume;
    }
    if (resume?.at !== undefined) {
      options.resumeSessionAt = resume.at;
    }
    return options;
  }

  private ready(starting: Restart): void {
    if (this.starting === starting) {
      this.starting = undefined;
      starting.ready.resolve(true);
    }
  }

  /** Fails the rewind whose agent stopped before it was ready: the next resumes the session. */
  private notReady(error: unknown): void {
    const starting = this.starting;
    if (starting === undefined) {
      return;
    }
    this.starting = undefined;
    this.resumePlainly = true;
    starting.ready.reject(error);
  }

  /**
   * Gives the agent the messages held, unless a rewind is under way or the agent is being set to
   * the model of the settings.
   */
  private release(): void {
    if (this.rewinding || this.following !== undefined) {
      return;
    }
    // The messages held when the service lets go stay queued in the service, which gives them to
    // the agent it starts next: given now, they would run a turn nobody waits for.
    if (!this.ending) {
      this.heldNow = 0;
      for (const message of this.held.splice(0)) {
        this.give(message);
      }
    }
    // A stopped session ends once the agent has handled every message it was given, those sent
    // behind a stop or a send now included.
    if (this.stopped && this.turn === undefined && this.stopsWaiting === 0) {
      this.inbox.end();
    }
  }

  /** Hands a message to the agent: it starts a turn when the agent is idle, else waits its queue. */
  private give(message: SDKUserMessage): void {
    if (this.turn === undefined) {
      this.working = true;
      this.opener = message.uuid;
      this.turn = Promise.withResolvers<boolean>();
    }
    this.waiting.push(message);
    this.inbox.push(message);
  }

  /**
   * Marks the messages under ids as no longer waiting in the queue of the agent. The message that
   * opened the turn leaving before the agent took it ends the work of the agent on that turn.
   */
  private leaveQueue(ids: readonly string[]): void {
    this.waiting = this.waiting.filter((message) => !ids.includes(message.uuid ?? ''));
    if (this.opener !== undefined && ids.includes(this.opener)) {
      this.opener = undefined;
      this.working = false;
    }
    this.settle();
    this.wake();
  }

  /**
   * Takes a message out of the queue the agent says it left: taken into a turn, or let go. A message
   * let go that no withdrawal waits for, nor the runner took out itself, is said to the service: the
   * user asked for it too late for the reply of the withdrawal, or the agent let it go on its own.
   */
  private left({ id, state }: Taking): void {
    const waited = this.waiting.some((message) => message.uuid === id);
    const leaving = this.leaving.get(id);
    if (leaving !== undefined) {
      leaving(state);
    } else if (waited && state !== 'started' && !this.emptyingQueue) {
      this.emit(
        create(EventSchema, {
          event: {
            case: 'messageDropped',
            value: { messageId: id, withdrawn: this.asked.has(id) },
          },
        }),
      );
    }
    this.asked.delete(id);
    this.leaveQueue([id]);
    this.queued(id);
    if (state !== 'started') {
      // The turn a message let go was waiting for may be over: what follows it comes next.
      this.release();
    }
  }

  /** Ends the turn once the agent has ended its own and nothing waits in its queue. */
  private settle(): void {
    if (!this.working && this.waiting.length === 0) {
      this.endTurn();
    }
  }

  private endTurn(): void {
    const turn = this.turn;
    this.turn = undefined;
    this.opener = undefined;
    turn?.resolve(true);
  }

  /**
   * Gives the agent a message of the user. While the agent works, the message waits in its queue
   * until the agent takes it in between two steps of its turn, or after it. A message sent now goes
   * before those waiting, after the others sent now: Claude Code stops the turn under way for it.
   */
  send(send: Send): void {
    const message: SDKUserMessage = {
      type: 'user',
      message: { role: 'user', content: contentOf(send) },
      // oxlint-disable-next-line unicorn/no-null -- the SDK marks a message of the user with null
      parent_tool_use_id: null,
    };
    // The agent tells by its identifier when it takes a message out of its queue: one the service
    // gave none of still needs one.
    message.uuid = (send.id === '' ? randomUUID() : send.id) as NonNullable<SDKUserMessage['uuid']>;
    // The agent keeps a message of the service as one nobody typed, never shown as the user's.
    if (send.synthetic) {
      message.isSynthetic = true;
    }
    if (send.now) {
      message.priority = 'now';
    }
    // A stop on its way as the agent takes the message into the turn under way would lose it with
    // the turn: the agent puts it back in its queue instead, as long as the model has not begun to
    // answer it. The 0.3.332 typings of the SDK leave the field out.
    (message as SDKUserMessage & { requeue_if_interrupted_within_ms?: number })[
      'requeue_if_interrupted_within_ms'
    ] = requeueWindow;
    // A message sent after a stop or a send now is no part of what they stop or send.
    if (this.stopsWaiting > 0) {
      this.behind.push(message);
      return;
    }
    this.hold(message);
    this.release();
  }

  /** Holds a message for the agent: one sent now before those waiting, after those sent now. */
  private hold(message: SDKUserMessage): void {
    if (message.priority === 'now') {
      this.held.splice(this.heldNow, 0, message);
      this.heldNow += 1;
    } else {
      this.held.push(message);
    }
  }

  /**
   * Stops what the agent is doing once it has every message given before: the turn of one it had
   * not read yet starts stopped. The messages waiting in its queue come next, all together, in the
   * order they were given. The stop is meant for the turn the user saw, with the messages queued
   * waiting: once one of them opened the turn under way, the turn the user stopped is over and this
   * one answers them, so it goes on. A turn that only took one of them in is the one the user saw,
   * which stops: the agent puts the message back in its queue when the model had not begun to
   * answer it.
   */
  async interrupt(queued: readonly string[] = []): Promise<void> {
    await this.whileStopping(async () => {
      const agent = await this.delivered();
      const opener = this.current[0]?.uuid;
      // An agent that tells nothing of what it takes is known to have taken a message only once a
      // turn of it ended.
      const answered = this.tellsTaking
        ? opener !== undefined && queued.includes(opener)
        : queued.some((id) => this.took.has(id));
      if (agent === undefined || answered) {
        return;
      }
      await this.stopTurn(agent);
    });
  }

  /**
   * Has the agent take a message waiting in its queue at once, as the send-now key of Claude Code
   * does: once the message is in the queue of the agent, the turn under way makes way for it, the
   * messages waiting going with it, in the order they were given. The commands and the sub-agents
   * the turn waits on go on in the background, and the turn takes the message in between two of
   * its steps; a turn that waits on none, as one whose model answers, stops for the message, and so
   * does that of an agent that cannot make way, while the message waits. Nothing changes once the
   * agent took it in.
   */
  async sendNow(id: string): Promise<void> {
    // A message sent while a stop or a send now waits is not given yet: its send now waits for it.
    if (this.behind.some((message) => message.uuid === id)) {
      this.nowBehind.push(id);
      return;
    }
    await this.whileStopping(async () => {
      let agent = await this.delivered();
      if (agent === undefined || !this.waits(id)) {
        return;
      }
      // A message the agent has not put in its queue yet, as it checks it, would wait its turn.
      if (this.tellsQueueing && !this.inQueue.has(id)) {
        await within(this.queueingOf(id).promise, this.queueTimeout);
        agent = this.agent;
        if (agent === undefined || !this.waits(id)) {
          return;
        }
      }
      // Claude Code would end the commands the turn waits on, which its own send-now key spares.
      if (await this.moveTasks(agent, id)) {
        return;
      }
      agent = this.agent;
      if (agent === undefined || !this.waits(id)) {
        return;
      }
      if (!this.capabilities.has(sendNowCapability)) {
        await this.stopTurn(agent);
        return;
      }
      const answer = await askToSendNow(agent, id);
      if (answer === undefined) {
        this.log(
          'the SDK offers no way to ask for a send now: the turn under way is stopped instead',
        );
        await this.stopTurn(agent);
      } else if (answer === 'nothing_waiting' && this.waits(id)) {
        // The agent found no such message waiting, though it never said it took it.
        this.log('the agent found no message to send now: the turn under way is stopped instead');
        await this.stopTurn(agent);
      }
    });
  }

  /**
   * Moves the commands and the sub-agents the turn under way waits on to the background, as Ctrl+B
   * does in Claude Code, so that the turn takes the message id in between two of its steps, and
   * returns whether the turn needs no stop for it: a task moved, or being moved by another send
   * now, the message gone from the queue, or the calls it waited for over. A command or a sub-agent
   * called runs as a task a while later: the send now waits for it, within taskTimeout, unless its
   * tool waits for the user to allow it. A call of another tool, or one waiting for the user, still
   * holds the turn once a task moved: the message comes once it is over.
   */
  private async moveTasks(agent: Query, id: string): Promise<boolean> {
    const tried = new Set<string>();
    const deadline = performance.now() + this.taskTimeout;
    let moved = 0;
    let waited = false;
    const making = (): boolean => moved > 0 || this.moved.size > 0;
    for (;;) {
      if (!this.waits(id)) {
        return true;
      }
      // An agent that took over is given the message again: the caller asks it.
      if (this.agent !== agent) {
        return false;
      }
      for (const call of this.foreground) {
        if (tried.has(call) || this.moved.has(call)) {
          continue;
        }
        tried.add(call);
        // Claude Code finds no task in the foreground for a call moved already, as a double click
        // would ask: the call is claimed before the request goes.
        this.moved.add(call);
        try {
          if (await agent.backgroundTasks(call)) {
            moved += 1;
          } else {
            this.moved.delete(call);
          }
        } catch {
          this.moved.delete(call);
          if (making()) {
            return true;
          }
          this.log(
            'the agent moved no task to the background: the turn under way is stopped instead',
          );
          return false;
        }
      }
      const calls = [...this.calls].filter(
        ([call, tool]) => taskTools.has(tool) && !tried.has(call) && !this.moved.has(call),
      );
      const starting = calls.filter(([call]) => !this.asking.has(call));
      if (starting.length === 0) {
        if (moved > 0) {
          this.log(`a send now moved ${String(moved)} task(s) to the background`);
        }
        // Once the calls it waited for are over, the turn takes the message at its next step.
        return making() || (waited && calls.length === 0);
      }
      const left = deadline - performance.now();
      if (left <= 0) {
        return making();
      }
      waited = true;
      await within(this.told.promise, left);
    }
  }

  /**
   * Follows the calls of tools of the turn under way, the agent's own, those of its sub-agents
   * apart, until their results, and those Claude Code runs as tasks in the foreground.
   */
  private followCalls(message: SDKMessage): void {
    if (message.type === 'assistant' && message.parent_tool_use_id === null) {
      for (const block of message.message.content) {
        if (block.type === 'tool_use') {
          this.calls.set(block.id, block.name);
        }
      }
    } else if (
      message.type === 'user' &&
      message.parent_tool_use_id === null &&
      Array.isArray(message.message.content)
    ) {
      for (const block of message.message.content) {
        if (block.type === 'tool_result') {
          this.calls.delete(block.tool_use_id);
          this.foreground.delete(block.tool_use_id);
          this.moved.delete(block.tool_use_id);
        }
      }
    } else if (message.type === 'system' && message.subtype === 'task_started') {
      const call = message.tool_use_id;
      if (call !== undefined && message.is_backgrounded !== true && this.calls.has(call)) {
        this.foreground.add(call);
      }
    } else if (message.type === 'result') {
      this.calls.clear();
      this.foreground.clear();
      this.moved.clear();
    }
  }

  /** Wakes a send now waiting for a call to run as a task. */
  private wake(): void {
    this.told.resolve(true);
    this.told = Promise.withResolvers<boolean>();
  }

  /**
   * Runs a stop or a send now: the messages sent meanwhile wait behind it, while the other
   * commands go on, and are held for the agent once no stop nor send now waits any more.
   */
  private async whileStopping(work: () => Promise<void>): Promise<void> {
    this.stopsWaiting += 1;
    try {
      await work();
    } finally {
      this.stopsWaiting -= 1;
      if (this.stopsWaiting === 0) {
        for (const message of this.behind.splice(0)) {
          this.hold(message);
        }
        this.release();
        for (const id of this.nowBehind.splice(0)) {
          void this.sendNow(id).catch(() => {});
        }
      }
    }
  }

  /**
   * Stops the turn under way, naming its messages: an agent that started a turn for a message
   * since, which the runner has not heard of yet, spares that turn, the stop being meant for the
   * one before. Without a message to name, as before the agent took the first, or with an SDK that
   * cannot ask, it is a plain interrupt.
   */
  private async stopTurn(agent: Query): Promise<void> {
    const named = this.namedTurn();
    const requester = requesterOf(agent);
    if (named.length === 0 || requester === undefined) {
      if (requester === undefined) {
        this.log('the SDK offers no way to name the turn a stop is for: it stops whatever runs');
      }
      await agent.interrupt();
      return;
    }
    const receipt = await requester.request({
      subtype: 'interrupt',
      for_user_message_uuids: named,
    });
    const putBack = receiptList(receipt, 'put_back');
    const lost = this.current
      .slice(1)
      .filter((message) => message.uuid !== undefined && !putBack.includes(message.uuid));
    if (receiptTurn(receipt) === 'stopped' && lost.length > 0) {
      this.log(
        `the stop ended a turn with ${String(lost.length)} message(s) it took in, which the agent did not put back`,
      );
    }
  }

  /**
   * The messages of the turn under way, the one that opened it first, at most maxNamed; before the
   * agent said it took one, the message given to open it; between two turns, those of the turn that
   * ended, which the agent may be about to follow with a turn of its own.
   */
  private namedTurn(): string[] {
    const ids = this.current.flatMap((message) =>
      message.uuid === undefined ? [] : [message.uuid],
    );
    if (ids.length > maxNamed) {
      return [ids[0] ?? '', ...ids.slice(-(maxNamed - 1))];
    }
    if (ids.length > 0) {
      return ids;
    }
    if (this.opener !== undefined) {
      return [this.opener];
    }
    return this.working ? [] : this.previous.slice(0, maxNamed);
  }

  /**
   * Waits, within deliveryTimeout, until the agent has every message given so far, and returns it:
   * those held while it takes the model of the settings, given once it has, and those the SDK has
   * yet to write to it. The SDK writes the messages of the inbox once the initialization of the
   * agent is written, and a control asked by then, as the models the service asks of an agent that
   * starts, can go ahead of them: a stop would reach an agent with nothing to stop yet.
   */
  private async delivered(): Promise<Query | undefined> {
    await within(
      (async () => {
        await this.following;
        await this.inbox.read();
        // The SDK writes a message as it reads it from the inbox: a turn of the event loop later,
        // it has.
        await new Promise((resolve) => setImmediate(resolve));
      })(),
      this.deliveryTimeout,
    );
    return this.agent;
  }

  /** Whether the message id waits in the queue of the agent. */
  private waits(id: string): boolean {
    return this.waiting.some((message) => message.uuid === id);
  }

  /** What waits for the message id to be in the queue of the agent, or gone from it. */
  private queueingOf(id: string): PromiseWithResolvers<boolean> {
    let queueing = this.queueing.get(id);
    if (queueing === undefined) {
      queueing = Promise.withResolvers<boolean>();
      this.queueing.set(id, queueing);
    }
    return queueing;
  }

  /** Records that the message id is in the queue of the agent, or gone from it, as it waits. */
  private queued(id: string): void {
    if (this.waits(id)) {
      this.inQueue.add(id);
    } else {
      this.inQueue.delete(id);
    }
    this.queueing.get(id)?.resolve(true);
    this.queueing.delete(id);
  }

  /**
   * Takes back into the queue a message the agent took into the turn under way and put back in its
   * queue, as a stop crossed it: it runs in a turn of its own.
   */
  private putBack(id: string): void {
    const index = this.current.findIndex((message) => message.uuid === id);
    const message = this.current[index];
    if (index <= 0 || message === undefined || this.waits(id)) {
      return;
    }
    this.current.splice(index, 1);
    this.took.delete(id);
    this.waiting.unshift(message);
  }

  /** Lets go of every send now that waits for a message to be in the queue of the agent. */
  private settleQueueing(): void {
    for (const queueing of this.queueing.values()) {
      queueing.resolve(true);
    }
    this.queueing.clear();
  }

  /**
   * Takes back a message of the user the agent has not taken yet, and replies whether it did: one
   * held leaves at once, one waiting in the queue of the agent leaves it unless the agent takes it
   * first.
   */
  async withdraw(withdraw: Withdraw): Promise<void> {
    await this.reply(withdraw.requestId, async () => ({
      case: 'withdrawn',
      value: { withdrawn: await this.takeBack(withdraw.messageId) },
    }));
  }

  private async takeBack(id: string): Promise<boolean> {
    if (id === '') {
      return false;
    }
    const behind = this.behind.findIndex((message) => message.uuid === id);
    if (behind !== -1) {
      this.behind.splice(behind, 1);
      return true;
    }
    const index = this.held.findIndex((message) => message.uuid === id);
    if (index !== -1) {
      this.held.splice(index, 1);
      if (index < this.heldNow) {
        this.heldNow -= 1;
      }
      return true;
    }
    const agent = this.agent;
    if (agent === undefined || !this.waiting.some((message) => message.uuid === id)) {
      return false;
    }
    this.asked.add(id);
    const left = new Promise<string>((resolve) => {
      this.leaving.set(id, resolve);
    });
    try {
      const cancelled = await cancelQueued(agent, id);
      if (cancelled !== false) {
        if (cancelled === true) {
          this.leaveQueue([id]);
        }
        return cancelled === true;
      }
      // A message on its way into a turn when the cancel comes may still be cancelled before the
      // turn takes it: the agent says which comes first.
      const state = await within(left, this.withdrawTimeout);
      return state !== late && state !== 'started';
    } finally {
      this.leaving.delete(id);
    }
  }

  /** Answers a permission request. */
  decide(decision: PermissionDecision): void {
    const request = this.pending.get(decision.requestId);
    request?.resolve(permissionResult(decision, request.suggestions));
  }

  /** Answers a call of a tool of the service. */
  answer(result: ToolResult): void {
    this.tools.answer(result);
  }

  /**
   * Changes the permission mode, and reports the mode now in effect: the agent may apply another
   * one, or refuse it, and an unknown mode changes nothing.
   */
  async setPermissionMode(mode: string): Promise<string> {
    const asked = mode === '' ? 'default' : mode;
    if (modes.has(asked) && this.agent !== undefined) {
      try {
        const applied = await this.agent.setPermissionMode(asked as PermissionMode);
        this.mode = applied?.mode ?? asked;
      } catch {
        // A refused mode leaves the one in effect, which the event below reports.
      }
    }
    this.emitMode();
    return this.mode;
  }

  private emitMode(): void {
    this.emit(
      create(EventSchema, {
        event: { case: 'permissionModeChanged', value: { mode: this.mode } },
      }),
    );
  }

  /** Changes the model, once the agent resuming its conversation took the model of the settings. */
  async setModel(model: string): Promise<void> {
    await this.following;
    await this.agent?.setModel(model === '' ? undefined : model);
    this.model = model;
  }

  /**
   * Replies with the models the agent can run, the model and the effort it runs with, and the model
   * the settings of the machine name; an agent resuming its conversation tells them once it took
   * the model of the settings.
   */
  async listModels(requestId: string): Promise<void> {
    await this.reply(requestId, async () => {
      await this.following;
      const agent = this.startedAgent();
      const [models, applied] = await Promise.all([
        agent.supportedModels(),
        appliedSettings(agent, this.settingsTimeout),
      ]);
      return {
        case: 'models',
        value: {
          models: models.map((model) => modelInfo(model)),
          appliedModel: applied.model,
          appliedEffort: applied.effort,
          configuredModel: applied.configured,
        },
      };
    });
  }

  /**
   * Replies with the slash commands and the skills the agent offers, telling which are skills and
   * which belong to the terminal from what an agent announces as a turn starts. An agent that has
   * run no turn yet has announced nothing: an agent aside, of the same folder and settings, runs one
   * to tell, so that the list is the same whether the agent has run a turn or not.
   */
  async listCommands(requestId: string): Promise<void> {
    await this.reply(requestId, async () => {
      // The agent aside takes seconds to start: it starts at once, beside the question.
      const [commands, announced] = await Promise.all([
        this.startedAgent().supportedCommands(),
        this.announced ?? this.announceOnce(),
      ]);
      return {
        case: 'commands',
        value: { commands: commands.map((command) => slashCommand(command, announced)) },
      };
    });
  }

  /** Asks an agent aside what the agent announces, once for every request that waits meanwhile. */
  private async announceOnce(): Promise<Announced> {
    this.announcing ??= this.announce().finally(() => {
      this.announcing = undefined;
    });
    return this.announcing;
  }

  /**
   * Reads what an agent announces as a turn starts from an agent aside, of the same folder and
   * settings, given a command Claude Code answers by itself: it calls no model, runs no tool and
   * keeps nothing on disk, so it goes without the hooks of the runner, the guard of Colony among
   * them, which would have nothing to judge, and the hooks of the user are turned off for it, those
   * of the administrator of the machine aside. An agent aside that fails, or announces nothing in
   * time, has neither skill nor command of the terminal to tell; the agent of the session tells
   * them once it does.
   */
  private async announce(): Promise<Announced> {
    const options = this.agentOptions();
    delete options.mcpServers;
    delete options.allowedTools;
    delete options.canUseTool;
    delete options.hooks;
    options.persistSession = false;
    options.enableFileCheckpointing = false;
    options.settings = { ...(options.settings as Settings | undefined), disableAllHooks: true };
    const inbox = new Inbox<SDKUserMessage>();
    inbox.push({
      type: 'user',
      message: { role: 'user', content: announcingCommand },
      // oxlint-disable-next-line unicorn/no-null -- the SDK marks a message of the user with null
      parent_tool_use_id: null,
    });
    let timer: ReturnType<typeof setTimeout> | undefined;
    const late = new Promise<false>((resolve) => {
      timer = setTimeout(() => {
        resolve(false);
      }, this.announceTimeout);
    });
    let agent: Query | undefined;
    try {
      agent = this.sdk.query({ prompt: inbox, options });
      const announced = await Promise.race([announcement(agent).catch(() => false as const), late]);
      if (announced !== false && announced !== undefined) {
        this.announced ??= announced;
        return this.announced;
      }
    } catch {
      // An agent aside that cannot start tells nothing.
    } finally {
      clearTimeout(timer);
      inbox.end();
      agent?.close();
    }
    return { skills: new Set(), terminalCommands: new Set() };
  }

  /**
   * Takes the session back to just before a message of the user, and replies with what changed in
   * the files. The turn under way is interrupted and its end awaited; the files get back their
   * content from the checkpoints the agent keeps, which cover the edits of its tools but not what
   * its commands changed; the conversation resumes in a new agent at the entry before the message,
   * and the reply waits until that agent is ready. The messages of the user that waited for their
   * turn when the rewind came are dropped with the conversation, and the reply names them; those
   * sent meanwhile wait for the new agent. Another rewind is refused.
   */
  async rewind(rewind: Rewind): Promise<void> {
    await this.reply(rewind.requestId, async () => {
      // Everything up to the swap of the inbox happens before any wait: a Send that follows the
      // Rewind goes to the agent that takes over.
      if (this.rewinding) {
        throw new Error('a rewind is under way');
      }
      const agent = this.startedAgent();
      const both = rewind.mode === RewindMode.CONVERSATION_AND_CODE;
      const code = both || rewind.mode === RewindMode.CODE;
      const conversation = both || rewind.mode === RewindMode.CONVERSATION;
      if (!code && !conversation) {
        throw new Error('no rewind mode');
      }
      this.rewinding = true;
      // The messages waiting when the rewind comes followed the message it goes back before: the
      // conversation they were written in is dropped with them, once the agent takes over.
      const dropping = [...this.held];
      const old = this.inbox;
      if (conversation) {
        this.inbox = new Inbox();
      }
      let handedOver = false;
      try {
        const { uuid, before } = await this.findMessage(rewind.messageId, rewind.againMessageId);
        const turn = this.turn;
        if (turn !== undefined) {
          dropping.push(...(await this.interruptAll(agent)));
          await turn.promise;
        }
        let rewound = {};
        if (code) {
          rewound = await this.rewindFiles(agent, uuid);
        }
        if (conversation) {
          const restart: Restart = { at: before, ready: Promise.withResolvers<boolean>() };
          this.restart = restart;
          handedOver = true;
          // The agent stops once it has read its inbox to the end.
          old.end();
          await restart.ready.promise.catch((error: unknown) => {
            const why = error instanceof Error ? error.message : String(error);
            // The files rewound stay so: the caller must know what changed.
            throw new PartlyDone(`the conversation goes on as it was: ${why}`, {
              case: 'rewound',
              value: rewound,
            });
          });
          rewound = { ...rewound, droppedMessageIds: this.drop(dropping) };
        }
        return { case: 'rewound', value: rewound };
      } finally {
        if (!handedOver) {
          this.inbox = old;
        }
        this.rewinding = false;
        this.release();
      }
    });
  }

  /**
   * Interrupts the turn under way and takes the messages waiting in the queue of the agent back
   * into those held, after the messages held that were sent now, so that the turn ends now; returns
   * them. An agent that cannot take them out of its queue leaves them there, and its turn ends once
   * it has taken them.
   */
  private async interruptAll(agent: Query): Promise<SDKUserMessage[]> {
    let cancelled: string[] = [];
    this.emptyingQueue = true;
    try {
      cancelled = await interruptWithQueue(agent);
    } catch {
      // An agent that cannot be interrupted still ends its turn.
    } finally {
      this.emptyingQueue = false;
    }
    const taken = this.waiting.filter(
      (message) => message.uuid !== undefined && cancelled.includes(message.uuid),
    );
    this.held.splice(this.heldNow, 0, ...taken);
    this.leaveQueue(cancelled);
    return taken;
  }

  /** Takes the messages given out of those held, and returns their ids. */
  private drop(messages: SDKUserMessage[]): string[] {
    const dropping = new Set(messages);
    this.heldNow = this.held.slice(0, this.heldNow).filter((m) => !dropping.has(m)).length;
    const kept = this.held.filter((m) => !dropping.has(m));
    this.held.splice(0, this.held.length, ...kept);
    return messages.flatMap((m) => (m.uuid === undefined ? [] : [m.uuid]));
  }

  /**
   * Rewinds the files to the message of the user messageId, and says what changed. Claude Code
   * tells the files and the lines a rewind changes only when it previews it: the preview comes
   * first, and says what the rewind changed unless the rewind says it itself.
   */
  private async rewindFiles(
    agent: Query,
    messageId: string,
  ): Promise<MessageInitShape<typeof RewoundSchema>> {
    const preview = await agent.rewindFiles(messageId, { dryRun: true });
    if (!preview.canRewind) {
      throw new Error(preview.error ?? 'the files cannot be rewound');
    }
    const result = await agent.rewindFiles(messageId);
    if (!result.canRewind) {
      throw new Error(result.error ?? 'the files cannot be rewound');
    }
    const told = result.filesChanged === undefined ? preview : result;
    return {
      filesChanged: told.filesChanged ?? [],
      insertions: told.insertions ?? 0,
      deletions: told.deletions ?? 0,
      skippedLinks: result.skippedLinks ?? 0,
    };
  }

  /**
   * Copies the conversation before a message of the user into a new session of the agent, and
   * replies with its identifier; the running session goes on untouched.
   */
  async fork(fork: Fork): Promise<void> {
    await this.reply(fork.requestId, async () => {
      const { before } = await this.findMessage(fork.messageId, fork.againMessageId);
      if (before === undefined) {
        return { case: 'forked', value: {} };
      }
      const { sessionId } = await this.sdk.forkSession(this.sessionId, {
        dir: this.start.cwd,
        upToMessageId: before,
      });
      return { case: 'forked', value: { sessionId } };
    });
  }

  /** Ends the session once the agent has handled what it was given. */
  stop(): void {
    this.stopped = true;
    this.tools.cancelAll();
    // Nobody answers a request once the session stops: refusing it lets the agent end its turn.
    for (const [requestId, request] of this.pending) {
      request.resolve(stopped);
      this.emit(
        create(EventSchema, { event: { case: 'permissionCancelled', value: { requestId } } }),
      );
    }
    this.release();
  }

  /** Fails the session at once: says Exited with why, then closes the agent and waits for it. */
  async fail(error: string): Promise<void> {
    this.stop();
    this.exit('failed', error);
    this.agent?.close();
    await this.running;
  }

  /**
   * Ends the session when the service is gone: stops it, interrupts the turn under way, which
   * nobody waits for any more, and gives the agent none of the messages held, then closes the
   * agent if it has not stopped within the grace, since nothing will ever command it again. An
   * agent left to finish its turn would keep the runner, and whoever stops it, waiting for the
   * whole grace.
   */
  async end(): Promise<void> {
    this.ending = true;
    this.stop();
    if (this.running === undefined) {
      return;
    }
    const agent = this.agent;
    if (this.turn !== undefined && agent !== undefined) {
      // The messages waiting in the queue of the agent stay queued in the service too. An agent
      // that cannot be interrupted is closed once the grace is over.
      void this.interruptAll(agent);
    }
    let timer: ReturnType<typeof setTimeout> | undefined;
    const grace = new Promise<boolean>((resolve) => {
      timer = setTimeout(() => {
        resolve(false);
      }, this.closeGrace);
    });
    const settled = await Promise.race([this.running.then(() => true), grace]);
    clearTimeout(timer);
    if (!settled) {
      this.agent?.close();
    }
    await this.running;
  }

  private options(start: Start): Options {
    // The tools of the tasks are what the service follows the tasks of the agent by.
    const agentEnvironment = {
      ...this.environment,
      CLAUDE_CODE_ENABLE_TODO_TOOLS: '1',
      ...start.env,
    };
    const hooks: Partial<Record<HookEvent, HookCallbackMatcher[]>> = {
      PostToolUse: [{ hooks: [this.toolDone] }],
      PostToolUseFailure: [{ hooks: [this.toolDone] }],
    };
    // The hooks of the agent apply to its sub-agents, and an agent taking over for a rewind is given
    // these options too: no shell command of the session escapes the guard.
    const guard = colonyGuard(agentEnvironment, start.cwd);
    if (guard !== undefined) {
      hooks.PreToolUse = [guard];
    }
    const options: Options = {
      cwd: start.cwd,
      includePartialMessages: true,
      pathToClaudeCodeExecutable: start.claudePath,
      env: agentEnvironment,
      systemPrompt: { type: 'preset', preset: 'claude_code', append: start.systemPromptAppend },
      // Questions and the tools that always ask still reach the user in bypass, and the session can
      // leave bypass or enter it at any time: the callback and the right to bypass are always given.
      canUseTool: this.canUseTool,
      allowDangerouslySkipPermissions: true,
      hooks,
      // The checkpoints of the files are what a rewind brings them back from.
      enableFileCheckpointing: true,
    };
    if (start.resume !== '') {
      options.resume = start.resume;
    } else if (start.sessionId !== '') {
      // The service names the new session before it starts, so that no one claims it first.
      options.sessionId = start.sessionId;
    }
    const folders = [...start.additionalDirectories, ...start.readOnlyDirectories];
    if (folders.length > 0) {
      options.additionalDirectories = folders;
    }
    if (start.readOnlyDirectories.length > 0) {
      // A rule that denies comes before the mode, the rules that allow and the callback: it holds in
      // bypass too, and whatever the mode becomes.
      options.disallowedTools = start.readOnlyDirectories.map((folder) => editsUnder(folder));
    }
    if (start.model !== '') {
      options.model = start.model;
    }
    if (efforts.has(start.effort)) {
      options.effort = start.effort as EffortLevel;
    }
    // An unknown mode must not fall back to a default that may allow more than was asked.
    const mode = start.permissionMode || 'default';
    if (!modes.has(mode)) {
      throw new Error(`unknown permission mode ${mode}`);
    }
    this.mode = mode;
    options.permissionMode = mode as PermissionMode;
    // A setting the user believes applied must not be dropped: invalid settings refuse to start.
    const settings = plugSettings(
      start.claudeSettingsJson === '' ? undefined : claudeSettings(start.claudeSettingsJson),
      start.plug,
    );
    if (settings !== undefined) {
      options.settings = settings;
      // By default the SDK puts the settings on the command line of claude, where any local process
      // reads them; sent in the initialize request instead, they never leave the pipe, and the SDK
      // ends the session if claude does not confirm them. The 0.3.332 typings lack the option.
      (options as Options & { settingsDelivery: 'initialize' }).settingsDelivery = 'initialize';
    }
    // The servers of the plug run beside the tools of the service, which keep their name.
    const servers = plugServers(start.plug);
    if (Object.keys(servers).length > 0) {
      options.mcpServers = servers;
    }
    if (start.tools.length > 0) {
      options.mcpServers = { ...servers, hubloo: this.tools.server(start.tools) };
      // The tools of the service act only on the session: the user is never asked about them. The
      // allow rule lets them past every mode, auto included, before any check; the callback allows
      // them too should a mode consult it first. Those that follow the mode get neither: Claude Code
      // decides them as its own tools.
      const names = start.tools
        .filter((definition) => !definition.followsPermissionMode)
        .map((definition) => qualifiedToolName(definition.name));
      options.allowedTools = names;
      this.serviceTools = new Set(names);
    }
    return options;
  }

  /**
   * Tells the service the folder the agent works in once each of its tool calls ends, failed or
   * not: a cd of its shell moves it, as into a worktree it made, even in a command that then fails,
   * and the message that opens a turn tells it only as the turn starts. A sub-agent may work in a
   * worktree of its own, which is not the folder of the session: its calls tell nothing.
   */
  private readonly toolDone: HookCallback = (input) => {
    if (input.agent_id === undefined && input.cwd !== '') {
      this.emit(
        create(EventSchema, { event: { case: 'workingFolder', value: { cwd: input.cwd } } }),
      );
    }
    return Promise.resolve({});
  };

  private readonly canUseTool: CanUseTool = async (
    toolName,
    input,
    { signal, toolUseID, blockedPath, suggestions },
  ) => {
    if (signal.aborted) {
      return cancelled;
    }
    if (this.stopped) {
      return stopped;
    }
    if (this.serviceTools.has(toolName)) {
      return { behavior: 'allow', updatedInput: input };
    }
    this.requests += 1;
    const requestId = `per_${String(this.requests)}`;
    // The agent aborts the request when it no longer needs the tool: the service must stop
    // waiting for the user too.
    const cancel = (): void => {
      this.pending.get(requestId)?.resolve(cancelled);
      this.emit(
        create(EventSchema, { event: { case: 'permissionCancelled', value: { requestId } } }),
      );
    };
    const answer = new Promise<PermissionResult>((resolve) => {
      this.pending.set(requestId, {
        resolve: (result) => {
          this.pending.delete(requestId);
          signal.removeEventListener('abort', cancel);
          this.asking.delete(toolUseID);
          this.wake();
          resolve(result);
        },
        suggestions: suggestions ?? [],
      });
    });
    signal.addEventListener('abort', cancel, { once: true });
    this.asking.add(toolUseID);
    this.wake();
    this.emit(
      create(EventSchema, {
        event: {
          case: 'permissionRequest',
          value: {
            requestId,
            toolName,
            inputJson: JSON.stringify(input),
            toolUseId: toolUseID,
            blockedPath: blockedPath ?? '',
            suggestionsJson:
              suggestions === undefined || suggestions.length === 0
                ? ''
                : JSON.stringify(suggestions),
          },
        },
      }),
    );
    return answer;
  };

  /** Answers the request requestId with what work returns, or with why it failed. */
  private async reply(requestId: string, work: () => Promise<ReplyResult>): Promise<void> {
    let result: ReplyResult = { case: undefined };
    let failed = '';
    try {
      result = await work();
    } catch (error: unknown) {
      failed = error instanceof Error ? error.message : String(error);
      if (error instanceof PartlyDone) {
        result = error.done;
      }
    }
    const reply = create(ReplySchema, { requestId, error: failed, result });
    this.emit(create(EventSchema, { event: { case: 'reply', value: reply } }));
  }

  private startedAgent(): Query {
    if (this.agent === undefined) {
      throw new Error('the agent has not started');
    }
    return this.agent;
  }

  /**
   * Finds the message of the user messageId in the conversation: its identifier there, and the one
   * of the entry right before it, undefined when the message opens the conversation. A message a
   * fork copied, from the session forked or from one that session was forked from, goes by another
   * identifier in the conversation than the one it was sent with. A message given again under
   * againId is found under messageId first: an agent that wrote it before keeps that first copy,
   * which comes before the other.
   */
  private async findMessage(
    messageId: string,
    againId = '',
  ): Promise<{ uuid: string; before: string | undefined }> {
    if (this.sessionId === '') {
      throw new Error('the agent has no session yet');
    }
    const messages = await this.sdk.getSessionMessages(this.sessionId, {
      dir: this.start.cwd,
      includeSystemMessages: true,
    });
    const users = messages.flatMap((message, index) =>
      message.type === 'user' ? [{ uuid: message.uuid, index }] : [],
    );
    for (const id of againId === '' ? [messageId] : [messageId, againId]) {
      let found = users.find((user) => user.uuid === id);
      if (found === undefined) {
        const copied = await this.copiedFrom(id);
        found = users.find((user) => copied.has(user.uuid));
      }
      if (found !== undefined) {
        return { uuid: found.uuid, before: messages[found.index - 1]?.uuid };
      }
    }
    throw new Error(`no message ${messageId} of the user in the session`);
  }

  /**
   * Returns the identifiers in the conversation of the entries forks copied from messageId, through
   * the sessions forked one from another.
   */
  private async copiedFrom(messageId: string): Promise<Set<string>> {
    const environment = { ...this.environment, ...this.start.env };
    const configDirectory =
      environment['CLAUDE_CONFIG_DIR'] ?? path.join(environment['HOME'] ?? homedir(), '.claude');
    const read = new Map<string, Promise<Map<string, ForkLink>>>();
    const linksOf = async (sessionId: string): Promise<Map<string, ForkLink>> => {
      let links = read.get(sessionId);
      if (links === undefined) {
        links = this.sdk.forkLinks(sessionId, configDirectory, this.start.cwd);
        read.set(sessionId, links);
      }
      return links;
    };
    const copies = new Set<string>();
    for (const [uuid, first] of await linksOf(this.sessionId)) {
      let link: ForkLink | undefined = first;
      for (let depth = 0; link !== undefined && depth < maxForkDepth; depth++) {
        if (link.messageUuid === messageId) {
          copies.add(uuid);
          break;
        }
        const links = await linksOf(link.sessionId);
        link = links.get(link.messageUuid);
      }
    }
    return copies;
  }

  private relay(message: SDKMessage): void {
    if ('session_id' in message && message.session_id !== '') {
      this.sessionId = message.session_id;
    }
    if (message.type === 'system' && message.subtype === 'init') {
      this.announced = announcedBy(message);
      this.capabilities = new Set(message.capabilities ?? []);
      if (this.starting !== undefined) {
        this.ready(this.starting);
      }
    }
    const taking = lifecycleOf(message);
    if (taking !== undefined) {
      this.tellsTaking = true;
      if (taking.state === 'queued') {
        this.tellsQueueing = true;
        this.putBack(taking.id);
        this.queued(taking.id);
      }
      if (taking.state === 'started') {
        this.working = true;
        this.opener = undefined;
        this.took.add(taking.id);
        const message = this.waiting.find((waiting) => waiting.uuid === taking.id);
        if (message !== undefined) {
          this.current.push(message);
        }
      }
      if (leavesQueue.has(taking.state)) {
        this.left(taking);
      }
    }
    if (message.type === 'assistant' || message.type === 'stream_event') {
      this.opener = undefined;
    }
    if (message.type === 'result') {
      this.interruptedLast = message.subtype === 'error_during_execution';
      this.working = false;
      // An agent that does not tell when it takes a message took, in the turn that ends, those its
      // result names, or the oldest it was given when it names none; a turn it ran on its own, as
      // an agent resumed does for a background task of the agent before it, took none.
      const named = stamps(message);
      const ownTurn = message.origin !== undefined && message.origin.kind !== 'human';
      const oldest = ownTurn ? undefined : this.waiting[0]?.uuid;
      const taken = named.length > 0 || this.tellsTaking || oldest === undefined ? named : [oldest];
      for (const id of taken) {
        this.took.add(id);
      }
      const turn = this.current.flatMap((message) =>
        message.uuid === undefined ? [] : [message.uuid],
      );
      if (turn.length > 0) {
        this.previous = turn;
      }
      this.current = [];
      this.leaveQueue(taken);
      this.release();
    }
    this.followCalls(message);
    this.wake();
    this.emit(
      create(EventSchema, {
        event: { case: 'agentMessage', value: { json: JSON.stringify(message) } },
      }),
    );
    // The agent changes its mode on its own, as when it leaves plan mode or a permission allowed
    // always switches it to accept the edits: the service must know the mode in effect.
    if (
      message.type === 'system' &&
      (message.subtype === 'init' || message.subtype === 'status') &&
      message.permissionMode !== undefined &&
      modes.has(message.permissionMode) &&
      message.permissionMode !== this.mode
    ) {
      this.mode = message.permissionMode;
      this.emitMode();
    }
  }

  private exit(reason: string, error: string, agentKilled = false): void {
    if (this.exited) {
      return;
    }
    this.exited = true;
    this.emit(
      create(EventSchema, { event: { case: 'exited', value: { reason, error, agentKilled } } }),
    );
  }
}

/**
 * Whether error says a signal the runner did not send ended Claude Code, which then stopped none of
 * what it ran in the background: the SDK tags the error so, and gives an agent the runner closed
 * an error of its own.
 */
function killedBySignal(error: unknown): boolean {
  return (
    typeof error === 'object' &&
    error !== null &&
    (error as { errorClass?: unknown }).errorClass === 'process_killed_by_signal'
  );
}

/** What an agent announces as a turn starts that its list of commands does not tell. */
interface Announced {
  skills: Set<string>;
  terminalCommands: Set<string>;
}

/** A command Claude Code answers by itself, without the model: its turn still announces. */
const announcingCommand = '/cost';

/** What an agent announces as its turn starts, undefined when the turn ends with nothing said. */
async function announcement(agent: Query): Promise<Announced | undefined> {
  for await (const message of agent) {
    if (message.type === 'system' && message.subtype === 'init') {
      return announcedBy(message);
    }
    if (message.type === 'result') {
      return undefined;
    }
  }
  return undefined;
}

function announcedBy(message: SDKSystemMessage): Announced {
  return {
    skills: new Set(message.skills),
    terminalCommands: new Set(message.terminal_slash_commands),
  };
}

function slashCommand(
  command: SlashCommand,
  announced: Announced,
): MessageInitShape<typeof SlashCommandSchema> {
  return {
    name: command.name,
    description: command.description,
    argumentHint: command.argumentHint,
    aliases: command.aliases ?? [],
    builtin: command.builtin ?? false,
    skill: announced.skills.has(command.name),
    terminalOnly: announced.terminalCommands.has(command.name),
  };
}

/** What Claude Code applies of the settings of an agent, and the model its settings name. */
interface Applied {
  model: string;
  effort: string;
  configured: string;
}

const nothingApplied: Applied = { model: '', effort: '', configured: '' };

/**
 * Reads the model and the effort Claude Code applies to an agent, after the settings of the
 * machine, of the session and of the account: the values the agent runs with, which a default
 * names nowhere else; and the model the settings name as written, which keeps the context window
 * the applied model drops. The SDK serves them without typing them, and a Claude Code that
 * predates them answers nothing, as one that takes longer than timeout: each value is then empty.
 */
async function appliedSettings(agent: Query, timeout: number): Promise<Applied> {
  const settings = await within(settingsOf(agent), timeout);
  if (settings === late || settings === undefined) {
    return nothingApplied;
  }
  const applied = isRecord(settings['applied']) ? settings['applied'] : {};
  const effective = isRecord(settings['effective']) ? settings['effective'] : {};
  return {
    model: text(applied['model']),
    effort: text(applied['effort']),
    configured: text(effective['model']),
  };
}

/**
 * What the agent tells of its settings; undefined when it tells nothing, being a Claude Code that
 * predates them, failing, or telling something else than settings.
 */
async function settingsOf(agent: Query): Promise<Record<string, unknown> | undefined> {
  const reader = agent as unknown as { getSettings?: () => Promise<unknown> };
  if (typeof reader.getSettings !== 'function') {
    return undefined;
  }
  try {
    const settings = await reader.getSettings();
    return isRecord(settings) ? settings : undefined;
  } catch {
    return undefined;
  }
}

/** The values Claude Code reads as true in a variable of its environment. */
const truthy = new Set(['1', 'true', 'yes', 'on']);

function isTruthy(value: string | undefined): boolean {
  return value !== undefined && truthy.has(value.trim().toLowerCase());
}

/**
 * The fewest tokens the context of an idle agent fills for Claude Code to compact it, and the least
 * its CLAUDE_CODE_IDLE_COMPACT_MIN_TOKENS may lower that to: below, the summary would save less
 * than the compaction costs.
 */
const idleCompactionTokens = 200_000;
const idleCompactionFloor = 100_000;

/**
 * What the settings and the environment of an agent allow of a compaction of its conversation
 * while it is idle, as Claude Code reads them for its own: compaction on, automatic compaction on,
 * idle compaction on, and the fewest tokens worth it. The variables the env of the settings names
 * win over those of the environment, as Claude Code applies them over its own.
 */
function idleCompaction(
  settings: Record<string, unknown>,
  environment: Record<string, string | undefined>,
): MessageInitShape<typeof IdleCompactionSchema> {
  const effective = isRecord(settings['effective']) ? settings['effective'] : {};
  const named = isRecord(effective['env']) ? effective['env'] : {};
  const variable = (name: string): string | undefined =>
    Object.hasOwn(named, name) ? text(named[name]) : environment[name];
  const allowed =
    effective['autoCompactEnabled'] !== false &&
    effective['idleCompaction'] !== false &&
    !isTruthy(variable('DISABLE_COMPACT')) &&
    !isTruthy(variable('DISABLE_AUTO_COMPACT'));
  const minTokens = variable('CLAUDE_CODE_IDLE_COMPACT_MIN_TOKENS')?.trim() ?? '';
  const asked = minTokens === '' ? Number.NaN : Number(minTokens);
  const tokens =
    Number.isSafeInteger(asked) && asked >= 1
      ? Math.max(idleCompactionFloor, asked)
      : idleCompactionTokens;
  return { allowed, minTokens: BigInt(tokens) };
}

/** What the agent tells of a message of its queue: its identifier and where it stands. */
interface Taking {
  id: string;
  state: string;
}

/**
 * The states after which a message no longer waits in the queue of the agent. A message said
 * completed while it still waits was let go without a turn, as Claude Code does with a message whose
 * identifier its conversation already holds.
 */
const leavesQueue = new Set(['started', 'cancelled', 'discarded', 'refused', 'completed']);

/**
 * What a message of the agent tells of a message of its queue, which Claude Code says as it queues
 * it, takes it into a turn, and is done with it; undefined for any other message. The 0.3.332
 * typings of the SDK leave these messages out.
 */
function lifecycleOf(message: SDKMessage): Taking | undefined {
  const told = message as unknown as { type?: unknown; command_uuid?: unknown; state?: unknown };
  if (
    told.type !== 'command_lifecycle' ||
    typeof told.command_uuid !== 'string' ||
    typeof told.state !== 'string'
  ) {
    return undefined;
  }
  return { id: told.command_uuid, state: told.state };
}

/** The identifiers of the messages of the user the turn a result ends took. */
function stamps(result: SDKResultMessage): string[] {
  return (
    result.user_message_uuids ??
    (result.user_message_uuid === undefined ? [] : [result.user_message_uuid])
  );
}

/**
 * Takes a message out of the queue of the agent before it takes it, and tells whether it did;
 * undefined when the agent cannot, having no such call or failing it. The 0.3.332 typings of the
 * SDK leave the call out.
 */
async function cancelQueued(agent: Query, id: string): Promise<boolean | undefined> {
  const canceller = agent as unknown as { cancelAsyncMessage?: (uuid: string) => Promise<unknown> };
  if (typeof canceller.cancelAsyncMessage !== 'function') {
    return undefined;
  }
  try {
    return (await canceller.cancelAsyncMessage(id)) === true;
  } catch {
    return undefined;
  }
}

/** The capability of an agent that makes way for a message sent now, as its send-now key does. */
const sendNowCapability = 'interrupt_send_now_v1';

/** The channel of the controls of the SDK, which its own controls go through. */
interface Requester {
  request: (request: object) => Promise<unknown>;
}

/**
 * The channel of the controls of the agent, for those the SDK has no call for, as its own interrupt
 * goes through it; undefined when the SDK no longer offers it. The typings of the SDK leave it out.
 */
function requesterOf(agent: Query): Requester | undefined {
  const requester = agent as unknown as { request?: unknown };
  return typeof requester.request === 'function' ? (agent as unknown as Requester) : undefined;
}

/** The answer of the agent to a control, the response the SDK resolves its request with. */
function responseOf(receipt: unknown): Record<string, unknown> {
  const response = isRecord(receipt) ? receipt['response'] : undefined;
  return isRecord(response) ? response : {};
}

/** The identifiers an interrupt receipt lists under key. */
function receiptList(receipt: unknown, key: string): string[] {
  const list = responseOf(receipt)[key];
  return Array.isArray(list) ? list.filter((id): id is string => typeof id === 'string') : [];
}

/** What an interrupt receipt says of the turn it was for: stopped, idle or spared, if it says. */
function receiptTurn(receipt: unknown): string {
  return text(responseOf(receipt)['turn']);
}

/**
 * Asks the agent to make way for the message id waiting in its queue, as the send-now key of Claude
 * Code does, and returns what it answered: stopped when it stopped its turn for the message,
 * delivering when it makes way otherwise or the message runs as its place comes, nothing_waiting
 * when it found the message taken in already. Undefined when the SDK offers no way to ask.
 */
async function askToSendNow(agent: Query, id: string): Promise<string | undefined> {
  const requester = requesterOf(agent);
  if (requester === undefined) {
    return undefined;
  }
  const receipt = await requester.request({
    subtype: 'interrupt',
    send_now: true,
    message_uuid: id,
  });
  return text(responseOf(receipt)['send_now']);
}

/**
 * Interrupts the agent and takes every message out of its queue, and returns the identifiers of
 * those it took out. The 0.3.332 typings of the SDK leave the option out; an agent that ignores it
 * takes none out.
 */
async function interruptWithQueue(agent: Query): Promise<string[]> {
  const interrupter = agent as unknown as {
    interrupt: (options: { cancelQueued: boolean }) => Promise<{ cancelled?: unknown } | undefined>;
  };
  const receipt = await interrupter.interrupt({ cancelQueued: true });
  const cancelled = receipt?.cancelled;
  return Array.isArray(cancelled)
    ? cancelled.filter((id): id is string => typeof id === 'string')
    : [];
}

/** What a promise that took longer than its time gives instead of its value. */
const late = Symbol('late');

/** The value of promise, or late when it takes longer than timeout. */
async function within<T>(promise: Promise<T>, timeout: number): Promise<T | typeof late> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const lateness = new Promise<typeof late>((resolve) => {
    timer = setTimeout(() => {
      resolve(late);
    }, timeout);
  });
  try {
    return await Promise.race([promise, lateness]);
  } finally {
    clearTimeout(timer);
  }
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null;
}

function text(value: unknown): string {
  return typeof value === 'string' ? value : '';
}

function modelInfo(model: ModelInfo): MessageInitShape<typeof ModelInfoSchema> {
  return {
    value: model.value,
    resolvedModel: model.resolvedModel ?? '',
    displayName: model.displayName,
    description: model.description,
    effortLevels: model.supportedEffortLevels ?? [],
    supportsFastMode: model.supportsFastMode ?? false,
    supportsAutoMode: model.supportsAutoMode ?? false,
  };
}
