import type {
  CanUseTool,
  EffortLevel,
  Options,
  PermissionMode,
  PermissionResult,
  PermissionUpdate,
  Query,
  SDKMessage,
  SDKUserMessage,
  Settings,
} from '@anthropic-ai/claude-agent-sdk';
import { create } from '@bufbuild/protobuf';

import {
  type Event,
  EventSchema,
  type PermissionDecision,
  type Send,
  type Start,
  type ToolResult,
} from './gen/hubloo/runner/v1/runner_pb.js';
import { Inbox } from './inbox.js';
import { AgentTools, defaultToolTimeout, qualifiedToolName } from './tools.js';
import { claudeCodeVersion, runnerVersion } from './version.js';

/** Starts the agent: the query of the SDK, or a fake of it in the tests. */
export type QueryFunction = (parameters: {
  prompt: AsyncIterable<SDKUserMessage>;
  options: Options;
}) => Query;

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
}

const defaultCloseGrace = 5000;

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

/** A permission request waiting for the decision of the user. */
interface PendingRequest {
  resolve: (result: PermissionResult) => void;
  suggestions: PermissionUpdate[];
}

/**
 * One agent session: it starts the agent with the settings of Start, gives it the messages of the
 * user, relays every message it emits, asks the service whether a tool may run and has the service
 * run its own tools.
 */
export class AgentSession {
  private readonly inbox = new Inbox<SDKUserMessage>();
  private readonly pending = new Map<string, PendingRequest>();
  private readonly tools: AgentTools;
  private readonly closeGrace: number;
  private agent: Query | undefined;
  private running: Promise<void> | undefined;
  private stopped = false;
  private exited = false;
  private mode = 'default';
  private requests = 0;
  /** The qualified names of the tools of the service, allowed without asking. */
  private serviceTools = new Set<string>();

  constructor(
    private readonly startQuery: QueryFunction,
    private readonly emit: (event: Event) => void,
    private readonly environment: Record<string, string | undefined>,
    timing: SessionTiming = {},
  ) {
    this.tools = new AgentTools(emit, timing.toolTimeout ?? defaultToolTimeout);
    this.closeGrace = timing.closeGrace ?? defaultCloseGrace;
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
      this.agent = this.startQuery({ prompt: this.inbox, options: this.options(start) });
      for await (const message of this.agent) {
        this.relay(message);
      }
      this.exit('done', '');
    } catch (error: unknown) {
      this.exit('failed', error instanceof Error ? error.message : String(error));
    }
  }

  /** Gives the agent a message of the user. */
  send(send: Send): void {
    const message: SDKUserMessage = {
      type: 'user',
      message: { role: 'user', content: send.text },
      // oxlint-disable-next-line unicorn/no-null -- the SDK marks a message of the user with null
      parent_tool_use_id: null,
    };
    if (send.id !== '') {
      message.uuid = send.id as NonNullable<SDKUserMessage['uuid']>;
    }
    this.inbox.push(message);
  }

  /** Stops what the agent is doing. */
  async interrupt(): Promise<void> {
    await this.agent?.interrupt();
  }

  /** Answers a permission request. */
  decide(decision: PermissionDecision): void {
    const request = this.pending.get(decision.requestId);
    if (request === undefined) {
      return;
    }
    if (!decision.allow) {
      request.resolve({ behavior: 'deny', message: decision.message || 'refused by the user' });
      return;
    }
    request.resolve(
      decision.always
        ? { behavior: 'allow', updatedPermissions: request.suggestions }
        : { behavior: 'allow' },
    );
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
    this.emit(
      create(EventSchema, {
        event: { case: 'permissionModeChanged', value: { mode: this.mode } },
      }),
    );
    return this.mode;
  }

  /** Changes the model. */
  async setModel(model: string): Promise<void> {
    await this.agent?.setModel(model === '' ? undefined : model);
  }

  /** Ends the session once the agent has handled what it was given. */
  stop(): void {
    this.stopped = true;
    this.inbox.end();
    this.tools.cancelAll();
    // Nobody answers a request once the session stops: refusing it lets the agent end its turn.
    for (const [requestId, request] of this.pending) {
      request.resolve(stopped);
      this.emit(
        create(EventSchema, { event: { case: 'permissionCancelled', value: { requestId } } }),
      );
    }
  }

  /** Fails the session at once: says Exited with why, then closes the agent and waits for it. */
  async fail(error: string): Promise<void> {
    this.stop();
    this.exit('failed', error);
    this.agent?.close();
    await this.running;
  }

  /**
   * Ends the session when the service is gone: stops it, then closes the agent if it has not
   * stopped within the grace, since nothing will ever command it again.
   */
  async end(): Promise<void> {
    this.stop();
    if (this.running === undefined) {
      return;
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
    const options: Options = {
      cwd: start.cwd,
      includePartialMessages: true,
      pathToClaudeCodeExecutable: start.claudePath,
      env: { ...this.environment, ...start.env },
      systemPrompt: { type: 'preset', preset: 'claude_code', append: start.systemPromptAppend },
      // Questions and the tools that always ask still reach the user in bypass, and the session can
      // leave bypass or enter it at any time: the callback and the right to bypass are always given.
      canUseTool: this.canUseTool,
      allowDangerouslySkipPermissions: true,
    };
    if (start.resume !== '') {
      options.resume = start.resume;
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
    if (start.claudeSettingsJson !== '') {
      options.settings = claudeSettings(start.claudeSettingsJson);
      // By default the SDK puts the settings on the command line of claude, where any local process
      // reads them; sent in the initialize request instead, they never leave the pipe, and the SDK
      // ends the session if claude does not confirm them. The 0.3.332 typings lack the option.
      (options as Options & { settingsDelivery: 'initialize' }).settingsDelivery = 'initialize';
    }
    if (start.tools.length > 0) {
      options.mcpServers = { hubloo: this.tools.server(start.tools) };
      // The tools of the service act only on the session: the user is never asked about them. The
      // allow rule lets them past every mode, auto included, before any check; the callback allows
      // them too should a mode consult it first.
      const names = start.tools.map((definition) => qualifiedToolName(definition.name));
      options.allowedTools = names;
      this.serviceTools = new Set(names);
    }
    return options;
  }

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
          resolve(result);
        },
        suggestions: suggestions ?? [],
      });
    });
    signal.addEventListener('abort', cancel, { once: true });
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
          },
        },
      }),
    );
    return answer;
  };

  private relay(message: SDKMessage): void {
    // The agent can change its mode on its own, such as when it leaves plan mode: the mode a
    // change of mode reports must be the one in effect.
    if (
      message.type === 'system' &&
      (message.subtype === 'init' || message.subtype === 'status') &&
      message.permissionMode !== undefined
    ) {
      this.mode = message.permissionMode;
    }
    this.emit(
      create(EventSchema, {
        event: { case: 'agentMessage', value: { json: JSON.stringify(message) } },
      }),
    );
  }

  private exit(reason: string, error: string): void {
    if (this.exited) {
      return;
    }
    this.exited = true;
    this.emit(create(EventSchema, { event: { case: 'exited', value: { reason, error } } }));
  }
}
