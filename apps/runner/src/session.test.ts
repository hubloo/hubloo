import { create } from '@bufbuild/protobuf';
import { describe, it } from 'vitest';

import {
  type Event,
  PermissionDecisionSchema,
  SendSchema,
  StartSchema,
  ToolResultSchema,
} from './gen/hubloo/runner/v1/runner_pb.js';
import { AgentSession, type SessionTiming } from './session.js';
import { fakeColony } from './testing/fake-colony.js';
import { type FakeBehaviour, fakeQuery } from './testing/fake-query.js';

function setup(timing?: SessionTiming, behaviour?: FakeBehaviour) {
  const { sdk, agent } = fakeQuery(behaviour);
  const events: Event[] = [];
  const session = new AgentSession(
    sdk,
    (event) => events.push(event),
    { PATH: '/bin', KEEP: 'runner' },
    timing,
  );
  return { session, agent, events };
}

const setTitle = {
  name: 'set_title',
  description: 'Names the session.',
  inputSchemaJson: JSON.stringify({
    type: 'object',
    properties: { title: { type: 'string' }, pinned: { type: 'boolean' } },
    required: ['title'],
  }),
};

const ask = {
  name: 'ask',
  description: 'Asks the user.',
  inputSchemaJson: JSON.stringify({ type: 'object' }),
  waitsForUser: true,
};

const addFolders = {
  name: 'add_folders',
  description: 'Adds folders to a task.',
  inputSchemaJson: JSON.stringify({
    type: 'object',
    properties: { folders: { type: 'array', items: { type: 'string' } } },
  }),
  followsPermissionMode: true,
};

const invocations = (events: Event[]) =>
  events.flatMap((event) => (event.event.case === 'toolInvocation' ? [event.event.value] : []));

const cancellations = (events: Event[]) =>
  events.flatMap((event) =>
    event.event.case === 'toolCancelled' ? [event.event.value.invocationId] : [],
  );

const send = (id: string, text: string) => create(SendSchema, { id, text });

const requests = (events: Event[]) =>
  events.flatMap((event) => (event.event.case === 'permissionRequest' ? [event.event.value] : []));

const requestIds = (events: Event[]) => requests(events).map((request) => request.requestId);

function waitFor(predicate: () => boolean): Promise<void> {
  return new Promise((resolve) => {
    const check = (): void => {
      if (predicate()) {
        resolve();
      } else {
        setTimeout(check, 1);
      }
    };
    check();
  });
}

describe.concurrent('AgentSession', () => {
  it('starts the agent with the settings of Start', async ({ expect }) => {
    const { session, agent } = setup();
    session.stop();

    await session.run(
      create(StartSchema, {
        cwd: '/work',
        resume: 'sess-1',
        model: 'claude-opus-5-5',
        effort: 'high',
        permissionMode: 'auto',
        env: { KEEP: 'session', ANTHROPIC_BASE_URL: 'https://proxy' },
        claudePath: '/bin/claude',
        systemPromptAppend: 'Name the session.',
      }),
    );

    expect(agent.options).toMatchObject({
      cwd: '/work',
      resume: 'sess-1',
      model: 'claude-opus-5-5',
      effort: 'high',
      permissionMode: 'auto',
      pathToClaudeCodeExecutable: '/bin/claude',
      includePartialMessages: true,
      env: {
        PATH: '/bin',
        KEEP: 'session',
        ANTHROPIC_BASE_URL: 'https://proxy',
        CLAUDE_CODE_ENABLE_TODO_TOOLS: '1',
      },
      systemPrompt: { type: 'preset', preset: 'claude_code', append: 'Name the session.' },
    });
  });

  it('gives the agent the folders it works in besides its own, when it has any', async ({
    expect,
  }) => {
    const several = setup();
    several.session.stop();
    await several.session.run(
      create(StartSchema, { cwd: '/work/api', additionalDirectories: ['/work/app', '/work/site'] }),
    );
    const one = setup();
    one.session.stop();
    await one.session.run(create(StartSchema, { cwd: '/work/api' }));

    expect(several.agent.options).toMatchObject({
      cwd: '/work/api',
      additionalDirectories: ['/work/app', '/work/site'],
    });
    expect(one.agent.options).not.toHaveProperty('additionalDirectories');
    expect(several.agent.options).not.toHaveProperty('disallowedTools');
  });

  it('denies the edits in the folders the agent only reads, in bypass too', async ({ expect }) => {
    const { session, agent } = setup();
    session.stop();
    await session.run(
      create(StartSchema, {
        cwd: '/work/api',
        permissionMode: 'bypassPermissions',
        additionalDirectories: ['/envs/app'],
        readOnlyDirectories: ['/work/My site', '/work/app'],
      }),
    );

    expect(agent.options).toMatchObject({
      permissionMode: 'bypassPermissions',
      additionalDirectories: ['/envs/app', '/work/My site', '/work/app'],
      disallowedTools: ['Edit(//work/My site/**)', 'Edit(//work/app/**)'],
    });
  });

  it('names a new session with the identifier of the service, and resumes by its own', async ({
    expect,
  }) => {
    const fresh = setup();
    fresh.session.stop();
    await fresh.session.run(
      create(StartSchema, { sessionId: '9d3c2b1a-4e5f-4a6b-8c7d-1e2f3a4b5c6d' }),
    );
    const resumed = setup();
    resumed.session.stop();
    await resumed.session.run(
      create(StartSchema, { resume: 'sess-1', sessionId: '9d3c2b1a-4e5f-4a6b-8c7d-1e2f3a4b5c6d' }),
    );

    expect(fresh.agent.options).toMatchObject({
      sessionId: '9d3c2b1a-4e5f-4a6b-8c7d-1e2f3a4b5c6d',
    });
    expect(fresh.agent.options).not.toHaveProperty('resume');
    expect(resumed.agent.options).toMatchObject({ resume: 'sess-1' });
    expect(resumed.agent.options).not.toHaveProperty('sessionId');
  });

  it('keeps asking in bypass mode, and may enter bypass later', async ({ expect }) => {
    for (const permissionMode of ['bypassPermissions', 'default']) {
      const { session, agent } = setup();
      session.stop();

      await session.run(create(StartSchema, { permissionMode }));

      expect(agent.options?.canUseTool).toBeTypeOf('function');
      expect(agent.options).toMatchObject({ allowDangerouslySkipPermissions: true });
    }
  });

  it('tells the folder the agent works in once each of its tool calls ends, failed or not, not those of its sub-agents', async ({
    expect,
  }) => {
    const { session, agent, events } = setup();
    session.stop();
    await session.run(create(StartSchema, { cwd: '/work' }));
    const done = agent.options?.hooks?.PostToolUse?.[0]?.hooks[0];
    const failed = agent.options?.hooks?.PostToolUseFailure?.[0]?.hooks[0];
    const call = {
      session_id: 'sess-1',
      transcript_path: '/work/sess-1.jsonl',
      tool_name: 'Bash',
      tool_input: { command: 'cd .worktrees/login && make test' },
      tool_use_id: 'tool-1',
    };
    const succeeded = { ...call, hook_event_name: 'PostToolUse', tool_response: '' } as const;
    const options = { signal: new AbortController().signal };

    const answer = await done?.({ ...succeeded, cwd: '/work/.worktrees/login' }, 'tool-1', options);
    await done?.(
      { ...succeeded, cwd: '/work/.claude/worktrees/agent-1', agent_id: 'agent-1' },
      'tool-1',
      options,
    );
    await done?.({ ...succeeded, cwd: '' }, 'tool-1', options);
    const failure = await failed?.(
      {
        ...call,
        hook_event_name: 'PostToolUseFailure',
        error: 'exit 2',
        cwd: '/work/.worktrees/api',
      },
      'tool-1',
      options,
    );

    expect(answer).toEqual({});
    expect(failure).toEqual({});
    expect(
      events.flatMap((event) =>
        event.event.case === 'workingFolder' ? [event.event.value.cwd] : [],
      ),
    ).toEqual(['/work/.worktrees/login', '/work/.worktrees/api']);
  });

  it('judges each shell command of an agent in a Colony environment with colony guard, in its folder and its environment', async ({
    expect,
    onTestFinished,
  }) => {
    const folder = await fakeColony(
      `printf '{"allowed":false,"rule":"heavy-tool","message":"%s %s %s"}\\n' "$(pwd -P)" "$KEEP" "$4"\nexit 2`,
      onTestFinished,
    );
    const { sdk, agent } = fakeQuery();
    const session = new AgentSession(sdk, () => {}, { PATH: folder, KEEP: 'runner' });
    session.stop();
    await session.run(
      create(StartSchema, {
        cwd: folder,
        env: { HUBLOO_COLONY_ENVIRONMENT: 'fix-login', KEEP: 'session' },
      }),
    );
    const guard = agent.options?.hooks?.PreToolUse?.[0];
    const command = {
      hook_event_name: 'PreToolUse',
      session_id: 'sess-1',
      transcript_path: '/work/sess-1.jsonl',
      cwd: '',
      tool_name: 'Bash',
      tool_input: { command: 'make test' },
      tool_use_id: 'tool-1',
    } as const;

    const answer = await guard?.hooks[0]?.(command, 'tool-1', {
      signal: new AbortController().signal,
    });

    expect(agent.options?.hooks?.PreToolUse).toHaveLength(1);
    expect(guard?.matcher).toBe('Bash|Monitor');
    expect(answer).toEqual({
      hookSpecificOutput: {
        hookEventName: 'PreToolUse',
        permissionDecision: 'deny',
        permissionDecisionReason: `${folder} session make test`,
      },
    });
    const outside = setup();
    outside.session.stop();
    await outside.session.run(create(StartSchema, { cwd: '/work' }));
    expect(outside.agent.options?.hooks).not.toHaveProperty('PreToolUse');
  });

  it('leaves out the settings Start does not give', async ({ expect }) => {
    const { session, agent } = setup();
    session.stop();

    await session.run(create(StartSchema, { effort: 'loud' }));

    expect(agent.options).not.toHaveProperty('resume');
    expect(agent.options).not.toHaveProperty('sessionId');
    expect(agent.options).not.toHaveProperty('model');
    expect(agent.options).not.toHaveProperty('effort');
    expect(agent.options).toMatchObject({ permissionMode: 'default' });
  });

  it('lays the settings of the user over those of the machine', async ({ expect }) => {
    const { session, agent } = setup();
    session.stop();

    await session.run(
      create(StartSchema, {
        claudeSettingsJson: JSON.stringify({ permissions: { allow: ['Bash(npm test)'] } }),
      }),
    );

    expect(agent.options?.settings).toStrictEqual({ permissions: { allow: ['Bash(npm test)'] } });
  });

  it('sends the settings in the initialize request, never on the command line', async ({
    expect,
  }) => {
    const { session, agent } = setup();
    session.stop();

    await session.run(create(StartSchema, { claudeSettingsJson: '{"model":"claude-opus-5-5"}' }));

    expect(agent.options).toHaveProperty('settings');
    expect(agent.options).toMatchObject({ settingsDelivery: 'initialize' });
  });

  it('gives no settings when Start has none', async ({ expect }) => {
    const { session, agent } = setup();
    session.stop();

    await session.run(create(StartSchema, {}));

    expect(agent.options).not.toHaveProperty('settings');
    expect(agent.options).not.toHaveProperty('settingsDelivery');
  });

  it('plugs a program into the agent: its hooks after those of the user, its servers beside those of the service', async ({
    expect,
  }) => {
    const own = { matcher: 'Bash', hooks: [{ type: 'command', command: 'audit' }] };
    const plugged = { hooks: [{ type: 'command', command: '/bin/remember hook session-start' }] };
    const server = { type: 'stdio', command: '/bin/remember', args: ['mcp'] };
    const { session, agent } = setup();
    session.stop();

    await session.run(
      create(StartSchema, {
        env: { REMEMBER_HOME: '/data/remember/usr-1' },
        claudeSettingsJson: JSON.stringify({ hooks: { SessionStart: [own] } }),
        tools: [setTitle],
        plug: {
          hooksJson: JSON.stringify({ SessionStart: [plugged] }),
          mcpServersJson: JSON.stringify({ remember: server, hubloo: server }),
        },
      }),
    );

    expect(agent.options?.settings).toStrictEqual({ hooks: { SessionStart: [own, plugged] } });
    expect(agent.options).toMatchObject({
      settingsDelivery: 'initialize',
      env: { REMEMBER_HOME: '/data/remember/usr-1' },
    });
    expect(agent.options?.hooks).toHaveProperty('PostToolUse');
    expect(agent.options?.mcpServers?.['remember']).toStrictEqual(server);
    expect(agent.options?.mcpServers?.['hubloo']).toMatchObject({ type: 'sdk', name: 'hubloo' });
  });

  it('gives the settings of a plug in the initialize request when the user wrote none', async ({
    expect,
  }) => {
    const hooks = { Stop: [{ hooks: [{ type: 'command', command: '/bin/remember hook stop' }] }] };
    const server = { type: 'stdio', command: '/bin/remember', args: ['mcp'] };
    const { session, agent } = setup();
    session.stop();

    await session.run(
      create(StartSchema, {
        plug: {
          hooksJson: JSON.stringify(hooks),
          mcpServersJson: JSON.stringify({ remember: server }),
        },
      }),
    );

    expect(agent.options?.settings).toStrictEqual({ hooks });
    expect(agent.options).toMatchObject({ settingsDelivery: 'initialize' });
    expect(agent.options?.mcpServers).toStrictEqual({ remember: server });
    expect(agent.options).not.toHaveProperty('allowedTools');
  });

  it('loads every settings file of the machine, so that a plug the user settings hold runs once', async ({
    expect,
  }) => {
    const { session, agent } = setup();
    session.stop();

    await session.run(create(StartSchema, { claudeSettingsJson: '{"model":"opus"}' }));

    expect(agent.options).not.toHaveProperty('settingSources');
  });

  it('refuses to start with a plug it cannot read, without quoting it', async ({ expect }) => {
    const { session, agent, events } = setup();
    session.stop();

    await session.run(create(StartSchema, { plug: { mcpServersJson: '["sk-secret"]' } }));

    expect(agent.options).toBeUndefined();
    const exited = events.at(-1)?.event;
    expect(exited?.case === 'exited' && exited.value).toStrictEqual(
      expect.objectContaining({
        reason: 'failed',
        error: 'the MCP servers of the plug are not a JSON object',
      }),
    );
    expect(JSON.stringify(events)).not.toContain('sk-secret');
  });

  it('refuses to start with settings that are not a JSON object, without quoting them', async ({
    expect,
  }) => {
    const cases = [
      {
        json: '{"env": {"API_KEY": "sk-secret"',
        error: 'the Claude Code settings are not valid JSON',
      },
      { json: '["sk-secret"]', error: 'the Claude Code settings are not a JSON object' },
      { json: '"sk-secret"', error: 'the Claude Code settings are not a JSON object' },
      { json: 'null', error: 'the Claude Code settings are not a JSON object' },
    ];
    for (const { json, error } of cases) {
      const { session, agent, events } = setup();
      session.stop();

      await session.run(create(StartSchema, { claudeSettingsJson: json }));

      expect(agent.options).toBeUndefined();
      const exited = events.at(-1)?.event;
      expect(exited?.case === 'exited' && exited.value).toStrictEqual(
        expect.objectContaining({ reason: 'failed', error }),
      );
      expect(JSON.stringify(events)).not.toContain('sk-secret');
    }
  });

  it('refuses to start with an unknown permission mode', async ({ expect }) => {
    const { session, agent, events } = setup();
    session.stop();

    await session.run(create(StartSchema, { permissionMode: 'reckless' }));

    expect(agent.options).toBeUndefined();
    const exited = events.at(-1)?.event;
    expect(exited?.case === 'exited' && exited.value).toMatchObject({
      reason: 'failed',
      error: 'unknown permission mode reckless',
    });
  });

  it('says ready, relays the messages of the agent, then says it is done', async ({ expect }) => {
    const { session, events } = setup();
    session.send(send('msg-1', 'hello'));
    session.stop();

    await session.run(create(StartSchema));

    expect(events.map((event) => event.event.case)).toEqual([
      'ready',
      'agentMessage',
      'agentMessage',
      'agentMessage',
      'exited',
    ]);
    const taken = events[1]?.event;
    expect(taken?.case === 'agentMessage' && taken.value.json).toContain('"state":"started"');
    const relayed = events[2]?.event;
    expect(relayed?.case === 'agentMessage' && relayed.value.json).toContain('echo hello');
    const exited = events[4]?.event;
    expect(exited?.case === 'exited' && exited.value.reason).toBe('done');
  });

  it('relays each event of the text the agent streams as it comes, before the message whole', async ({
    expect,
  }) => {
    const { session, events } = setup();
    const words = ['Salut', ' !', ' Comment', ' puis-je', " t'aider", ' ?'];
    session.send(send('msg-1', `stream:${words.join('')}`));
    session.stop();
    const relayed = (): Record<string, unknown>[] =>
      events.flatMap((event) =>
        event.event.case === 'agentMessage'
          ? [JSON.parse(event.event.value.json) as Record<string, unknown>]
          : [],
      );
    const deltas = (): string[] =>
      relayed().flatMap((message) => {
        const event = message['event'] as { delta?: { text?: string } } | undefined;
        return event?.delta?.text === undefined ? [] : [event.delta.text];
      });

    const running = session.run(create(StartSchema));
    await waitFor(() => deltas().length > 0);
    // The first word is out while the agent still writes the others.
    expect(deltas().length).toBeLessThan(words.length);
    expect(relayed().some((message) => message['type'] === 'assistant')).toBe(false);
    await running;

    expect(deltas()).toEqual(words);
    const types = relayed().map((message) => message['type']);
    expect(types.lastIndexOf('stream_event')).toBeLessThan(types.indexOf('assistant'));
  });

  it('relays the limits of the subscription as the agent reports them', async ({ expect }) => {
    const { session, events } = setup();
    session.send(send('msg-1', 'limits'));
    session.stop();

    await session.run(create(StartSchema));

    const limits = events.flatMap((event) =>
      event.event.case === 'agentMessage' && event.event.value.json.includes('rate_limit_event')
        ? [event.event.value.json]
        : [],
    );
    expect(limits).toHaveLength(1);
    expect(limits[0]).toContain(
      '"unifiedWindows":{"seven_day":{"utilization":0.3757,"resetsAt":1796137200}}',
    );
  });

  it('relays the retries of an unreachable API and the failure the turn ends on, then takes the next message', async ({
    expect,
  }) => {
    const { session, events } = setup();
    session.send(send('msg-1', 'unreachable'));
    session.send(send('msg-2', 'again'));
    session.stop();

    await session.run(create(StartSchema));

    const relayed = events
      .flatMap((event) =>
        event.event.case === 'agentMessage'
          ? [JSON.parse(event.event.value.json) as Record<string, unknown>]
          : [],
      )
      .filter((message) => message['type'] !== 'command_lifecycle');
    expect(relayed.slice(0, 4)).toMatchObject([
      // oxlint-disable-next-line unicorn/no-null -- no response came, the SDK says null
      { type: 'system', subtype: 'api_retry', attempt: 1, max_retries: 10, error_status: null },
      { type: 'system', subtype: 'api_retry', attempt: 2, max_retries: 10, error: 'unknown' },
      { type: 'assistant', error: 'unknown' },
      { type: 'result', is_error: true },
    ]);
    expect(relayed.slice(4)).toMatchObject([
      { type: 'assistant', message: { content: [{ text: 'echo again' }] } },
      { type: 'result', is_error: false },
    ]);
    const exited = events.at(-1)?.event;
    expect(exited?.case === 'exited' && exited.value.reason).toBe('done');
  });

  it('gives the agent the messages of the user with their identifier', async ({ expect }) => {
    const { session, agent } = setup();
    session.send(send('msg-7', 'hi'));
    session.stop();

    await session.run(create(StartSchema));

    expect(agent.received[0]).toMatchObject({
      uuid: 'msg-7',
      message: { role: 'user', content: 'hi' },
    });
    expect(agent.received[0]).not.toHaveProperty('isSynthetic');
  });

  it('gives the agent a message of the service as one nobody typed', async ({ expect }) => {
    const { session, agent } = setup();
    session.send(create(SendSchema, { id: 'msg-8', text: 'Go on.', synthetic: true }));
    session.stop();

    await session.run(create(StartSchema));

    expect(agent.received[0]).toMatchObject({
      uuid: 'msg-8',
      message: { role: 'user', content: 'Go on.' },
      isSynthetic: true,
    });
  });

  it('gives the agent the images of a message before its text', async ({ expect }) => {
    const { session, agent } = setup();
    session.send(
      create(SendSchema, {
        id: 'msg-1',
        text: 'What is wrong here?',
        images: [
          { mediaType: 'image/png', data: new Uint8Array([1, 2, 3]) },
          { mediaType: 'image/webp', data: new Uint8Array([4, 5]) },
        ],
      }),
    );
    session.send(
      create(SendSchema, {
        id: 'msg-2',
        images: [{ mediaType: 'image/jpeg', data: new Uint8Array([6]) }],
      }),
    );
    session.stop();

    await session.run(create(StartSchema));

    expect(agent.received.map((message) => message.message.content)).toEqual([
      [
        { type: 'image', source: { type: 'base64', media_type: 'image/png', data: 'AQID' } },
        { type: 'image', source: { type: 'base64', media_type: 'image/webp', data: 'BAU=' } },
        { type: 'text', text: 'What is wrong here?' },
      ],
      [{ type: 'image', source: { type: 'base64', media_type: 'image/jpeg', data: 'Bg==' } }],
    ]);
  });

  it('says it is done when the agent stops by itself', async ({ expect }) => {
    const { session, events } = setup();
    session.send(send('msg-1', 'exit'));

    await session.run(create(StartSchema));

    const exited = events.at(-1)?.event;
    expect(exited?.case === 'exited' && exited.value.reason).toBe('done');
  });

  it('waits for the turn of a message past the turn a resumed agent runs on its own', async ({
    expect,
  }) => {
    const { session, agent, events } = setup(undefined, { outlived: true });
    session.send(send('msg-1', 'still there?'));
    session.stop();

    await session.run(create(StartSchema, { resume: 'fake-1' }));

    expect(agent.received.map((message) => message.uuid)).toEqual(['msg-1']);
    expect(events.some((event) => event.event.case === 'messageDropped')).toBe(false);
    const exited = events.at(-1)?.event;
    expect(exited?.case === 'exited' && exited.value.reason).toBe('done');
  });

  it('says a message the resumed agent let go without a turn was dropped', async ({ expect }) => {
    const { session, agent, events } = setup(undefined, { outlived: true, holds: ['msg-1'] });
    session.send(send('msg-1', 'and now?'));
    session.stop();

    await session.run(create(StartSchema, { resume: 'fake-1' }));

    expect(agent.received).toEqual([]);
    const dropped = events.flatMap((event) =>
      event.event.case === 'messageDropped' ? [event.event.value] : [],
    );
    expect(dropped).toMatchObject([{ messageId: 'msg-1', withdrawn: false }]);
  });

  it('says it failed when the agent fails', async ({ expect }) => {
    const { session, events } = setup();
    session.send(send('msg-1', 'fail'));

    await session.run(create(StartSchema));

    const exited = events.at(-1)?.event;
    expect(exited?.case === 'exited' && exited.value).toMatchObject({
      reason: 'failed',
      error: 'the agent failed',
      agentKilled: false,
    });
  });

  it('says a signal killed the agent, which stopped none of its commands', async ({ expect }) => {
    const { session, events } = setup();
    session.send(send('msg-1', 'killed'));

    await session.run(create(StartSchema));

    const exited = events.at(-1)?.event;
    expect(exited?.case === 'exited' && exited.value).toMatchObject({
      reason: 'failed',
      error: 'Claude Code process terminated by signal SIGKILL',
      agentKilled: true,
    });
  });

  it('says a stopped agent a signal killed on its way out was killed', async ({ expect }) => {
    const { session, events } = setup();
    session.send(send('msg-1', 'killed'));
    session.stop();

    await session.run(create(StartSchema));

    const exited = events.at(-1)?.event;
    expect(exited?.case === 'exited' && exited.value).toMatchObject({
      reason: 'stopped',
      agentKilled: true,
    });
  });

  it('asks for a permission and runs the tool once allowed always', async ({ expect }) => {
    const { session, agent, events } = setup();
    session.send(send('msg-1', 'tool:Bash'));
    const running = session.run(create(StartSchema));

    await waitFor(() => events.some((event) => event.event.case === 'permissionRequest'));
    const request = events.find((event) => event.event.case === 'permissionRequest')?.event;
    expect(request?.case === 'permissionRequest' && request.value).toMatchObject({
      toolName: 'Bash',
      inputJson: '{"command":"ls"}',
      toolUseId: 'toolu_1',
      suggestionsJson: JSON.stringify([
        { type: 'addRules', rules: [], behavior: 'allow', destination: 'localSettings' },
      ]),
    });
    const requestId = request?.case === 'permissionRequest' ? request.value.requestId : '';
    session.decide(create(PermissionDecisionSchema, { requestId, allow: true, always: true }));
    session.decide(create(PermissionDecisionSchema, { requestId, allow: false }));
    session.stop();
    await running;

    expect(agent.permissions).toEqual([
      {
        behavior: 'allow',
        updatedPermissions: [
          { type: 'addRules', rules: [], behavior: 'allow', destination: 'localSettings' },
        ],
      },
    ]);
  });

  it('allows once or refuses with a reason', async ({ expect }) => {
    const { session, agent, events } = setup();
    session.send(send('msg-1', 'tool:Edit'));
    session.send(send('msg-2', 'tool:Bash'));
    const running = session.run(create(StartSchema));

    const requestIds = (): string[] =>
      events.flatMap((event) =>
        event.event.case === 'permissionRequest' ? [event.event.value.requestId] : [],
      );
    await waitFor(() => requestIds().length === 1);
    session.decide(
      create(PermissionDecisionSchema, { requestId: requestIds()[0] ?? '', allow: true }),
    );
    await waitFor(() => requestIds().length === 2);
    session.decide(
      create(PermissionDecisionSchema, { requestId: requestIds()[1] ?? '', allow: false }),
    );
    session.stop();
    await running;

    expect(agent.permissions).toEqual([
      { behavior: 'allow' },
      { behavior: 'deny', message: 'refused by the user' },
    ]);
  });

  it('gives no suggestions when the agent suggests none', async ({ expect }) => {
    const { session, agent, events } = setup({}, { suggestions: [] });
    session.send(send('msg-1', 'tool:Bash'));
    const running = session.run(create(StartSchema));

    await waitFor(() => requestIds(events).length === 1);
    const request = events.find((event) => event.event.case === 'permissionRequest')?.event;
    expect(request?.case === 'permissionRequest' && request.value.suggestionsJson).toBe('');
    session.decide(
      create(PermissionDecisionSchema, {
        requestId: requestIds(events)[0] ?? '',
        allow: true,
        always: true,
      }),
    );
    session.stop();
    await running;

    expect(agent.permissions).toEqual([{ behavior: 'allow', updatedPermissions: [] }]);
  });

  it('runs the tool with the input and the permission updates of the decision', async ({
    expect,
  }) => {
    const { session, agent, events } = setup();
    session.send(send('msg-1', 'tool:AskUserQuestion'));
    session.send(send('msg-2', 'tool:Bash'));
    const running = session.run(create(StartSchema));

    const answered = { questions: [], answers: { 'Which library?': 'date-fns' } };
    const updates = [
      {
        type: 'addRules',
        rules: [{ toolName: 'Bash', ruleContent: 'npm test' }, { toolName: 'Read' }],
        behavior: 'allow',
        destination: 'localSettings',
      },
      { type: 'setMode', mode: 'acceptEdits', destination: 'session' },
      { type: 'addDirectories', directories: ['/tmp/build'], destination: 'session' },
    ];
    await waitFor(() => requestIds(events).length === 1);
    session.decide(
      create(PermissionDecisionSchema, {
        requestId: requestIds(events)[0] ?? '',
        allow: true,
        updatedInputJson: JSON.stringify(answered),
      }),
    );
    await waitFor(() => requestIds(events).length === 2);
    session.decide(
      create(PermissionDecisionSchema, {
        requestId: requestIds(events)[1] ?? '',
        allow: true,
        always: true,
        updatedPermissionsJson: JSON.stringify(updates),
      }),
    );
    session.stop();
    await running;

    expect(agent.permissions).toEqual([
      { behavior: 'allow', updatedInput: answered },
      { behavior: 'allow', updatedPermissions: updates },
    ]);
  });

  it('refuses the tool when the decision cannot be read', async ({ expect }) => {
    const unreadable = [
      { updatedInputJson: '{"answers":' },
      { updatedInputJson: '["date-fns"]' },
      { updatedInputJson: 'null' },
      { updatedPermissionsJson: '{"type":"addRules"}' },
      { updatedPermissionsJson: '[null]' },
      { updatedPermissionsJson: '[{"type":"addRules"}]' },
      { updatedPermissionsJson: '[{"type":1,"destination":"localSettings"}]' },
      { updatedPermissionsJson: '[{"type":"setMode","mode":"plan","destination":"elsewhere"}]' },
      { updatedPermissionsJson: '[{"type":"forget","destination":"session"}]' },
      {
        updatedPermissionsJson: '[{"type":"addRules","behavior":"allow","destination":"session"}]',
      },
      {
        updatedPermissionsJson:
          '[{"type":"addRules","rules":[{}],"behavior":"allow","destination":"session"}]',
      },
      {
        updatedPermissionsJson:
          '[{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":1}],"behavior":"allow","destination":"session"}]',
      },
      {
        updatedPermissionsJson:
          '[{"type":"removeRules","rules":[],"behavior":"always","destination":"session"}]',
      },
      { updatedPermissionsJson: '[{"type":"setMode","mode":"reckless","destination":"session"}]' },
      {
        updatedPermissionsJson:
          '[{"type":"addDirectories","directories":[1],"destination":"session"}]',
      },
      { updatedPermissionsJson: '[{"type":"removeDirectories","destination":"session"}]' },
    ];
    const { session, agent, events } = setup();
    for (const [index] of unreadable.entries()) {
      session.send(send(`msg-${String(index)}`, 'tool:Bash'));
    }
    const running = session.run(create(StartSchema));

    for (const [index, decision] of unreadable.entries()) {
      await waitFor(() => requestIds(events).length === index + 1);
      session.decide(
        create(PermissionDecisionSchema, {
          requestId: requestIds(events)[index] ?? '',
          allow: true,
          ...decision,
        }),
      );
    }
    session.stop();
    await running;

    expect(agent.permissions).toEqual(
      unreadable.map(() => ({
        behavior: 'deny',
        message: 'the answer of the user could not be read',
      })),
    );
  });

  it('interrupts, changes the mode and the model of the running agent', async ({ expect }) => {
    const { session, agent, events } = setup();
    const running = session.run(create(StartSchema, { permissionMode: 'acceptEdits' }));

    await session.interrupt();
    expect(await session.setPermissionMode('plan')).toBe('plan');
    expect(await session.setPermissionMode('reckless')).toBe('plan');
    expect(await session.setPermissionMode('')).toBe('default');
    await session.setModel('claude-sonnet-5-5');
    await session.setModel('');
    session.stop();
    await running;

    expect(agent.interrupts).toBe(1);
    expect(agent.modes).toEqual(['plan', 'default']);
    expect(agent.models).toEqual(['claude-sonnet-5-5', undefined]);
    expect(
      events.flatMap((event) =>
        event.event.case === 'permissionModeChanged' ? [event.event.value.mode] : [],
      ),
    ).toEqual(['plan', 'plan', 'default']);
  });

  it('gives the agent a model with its context window as it is named', async ({ expect }) => {
    const { session, agent } = setup();
    const running = session.run(create(StartSchema, { model: 'opus[1m]' }));

    await session.setModel('sonnet[1m]');
    session.stop();
    await running;

    expect(agent.options).toMatchObject({ model: 'opus[1m]' });
    expect(agent.models).toEqual(['sonnet[1m]']);
  });

  it('reports the mode the agent applies, or keeps it when refused', async ({ expect }) => {
    const applying = setup({}, { appliedMode: 'default' });
    const running = applying.session.run(create(StartSchema, { permissionMode: 'plan' }));
    expect(await applying.session.setPermissionMode('bypassPermissions')).toBe('default');
    applying.session.stop();
    await running;

    const refusing = setup({}, { failControls: true });
    const refused = refusing.session.run(create(StartSchema, { permissionMode: 'plan' }));
    expect(await refusing.session.setPermissionMode('auto')).toBe('plan');
    refusing.session.stop();
    await refused;
  });

  it('follows and reports the mode the agent changes on its own', async ({ expect }) => {
    const { session, events } = setup();
    for (const [index, change] of [
      'system:init:default',
      'system:init:plan',
      'system:status:acceptEdits',
      'system:status',
      'system:status:dontAsk',
      'system:status:acceptEdits',
    ].entries()) {
      session.send(send(`msg-${String(index)}`, change));
    }
    const running = session.run(create(StartSchema));

    await waitFor(
      () => events.filter((event) => event.event.case === 'agentMessage').length === 24,
    );
    expect(await session.setPermissionMode('reckless')).toBe('acceptEdits');
    session.stop();
    await running;

    expect(
      events.flatMap((event) =>
        event.event.case === 'permissionModeChanged' ? [event.event.value.mode] : [],
      ),
    ).toEqual(['plan', 'acceptEdits', 'acceptEdits']);
  });

  it('says it stopped when the agent exits with an error once stopped', async ({ expect }) => {
    const { session, events } = setup({}, { exitsWithError: true });
    session.send(send('msg-1', 'hi'));
    const running = session.run(create(StartSchema));
    await waitFor(() => events.some((event) => event.event.case === 'agentMessage'));

    session.stop();
    await running;

    const exited = events.at(-1)?.event;
    expect(exited?.case === 'exited' && exited.value).toMatchObject({
      reason: 'stopped',
      error: 'Claude Code process exited with code 1',
    });
  });

  it('ends well when the agent exits with an error after an interrupted turn', async ({
    expect,
  }) => {
    const { session, events } = setup();
    session.send(send('msg-1', 'tool:Bash'));
    const running = session.run(create(StartSchema));
    await waitFor(() => requestIds(events).length === 1);

    await session.interrupt();
    session.stop();
    await running;

    const exited = events.at(-1)?.event;
    expect(exited?.case === 'exited' && exited.value).toMatchObject({ reason: 'done', error: '' });
  });

  it('reports the mode in effect before the agent starts', async ({ expect }) => {
    const { session } = setup();

    expect(await session.setPermissionMode('plan')).toBe('default');
  });

  it('offers the tools of the service, allowed without asking', async ({ expect }) => {
    const { session, agent, events } = setup();
    session.send(send('msg-1', 'tool:mcp__hubloo__set_title'));
    session.send(send('msg-2', 'tool:mcp__hubloo__complete_session'));
    session.send(send('msg-3', 'tool:mcp__other__set_title'));
    const running = session.run(
      create(StartSchema, {
        tools: [setTitle, { name: 'complete_session', description: 'Ends the session.' }],
      }),
    );

    await waitFor(() => events.some((event) => event.event.case === 'permissionRequest'));
    session.stop();
    await running;

    expect(agent.options?.mcpServers?.['hubloo']).toMatchObject({ type: 'sdk', name: 'hubloo' });
    expect(agent.options?.allowedTools).toEqual([
      'mcp__hubloo__set_title',
      'mcp__hubloo__complete_session',
    ]);
    expect(agent.permissions.slice(0, 2)).toEqual([
      { behavior: 'allow', updatedInput: { command: 'ls' } },
      { behavior: 'allow', updatedInput: { command: 'ls' } },
    ]);
    const requests = events.flatMap((event) =>
      event.event.case === 'permissionRequest' ? [event.event.value.toolName] : [],
    );
    expect(requests).toEqual(['mcp__other__set_title']);
  });

  it('runs a tool that follows the permission mode without asking in bypass alone', async ({
    expect,
  }) => {
    const input = '{"folders":["/work/api","/work/app"]}';
    const call = send('msg-1', `use:add_folders ${input}`);
    const tools = [setTitle, addFolders];

    const bypass = setup();
    bypass.session.send(call);
    const bypassing = bypass.session.run(
      create(StartSchema, { permissionMode: 'bypassPermissions', tools }),
    );
    await waitFor(() => invocations(bypass.events).length === 1);
    bypass.session.stop();
    await bypassing;
    expect(requests(bypass.events)).toEqual([]);
    expect(invocations(bypass.events)).toMatchObject([{ name: 'add_folders', inputJson: input }]);

    for (const permissionMode of ['default', 'acceptEdits', 'plan']) {
      const { session, events } = setup();
      session.send(call);
      const running = session.run(create(StartSchema, { permissionMode, tools }));
      await waitFor(() => requests(events).length === 1);
      expect(requests(events), permissionMode).toMatchObject([
        { toolName: 'mcp__hubloo__add_folders', inputJson: input },
      ]);
      expect(invocations(events), 'nothing runs before the answer').toEqual([]);
      session.decide(
        create(PermissionDecisionSchema, { requestId: requestIds(events)[0] ?? '', allow: true }),
      );
      await waitFor(() => invocations(events).length === 1);
      session.stop();
      await running;
      expect(invocations(events), permissionMode).toMatchObject([
        { name: 'add_folders', inputJson: input },
      ]);
    }
  });

  it('never runs a tool that follows the permission mode once the user refused it', async ({
    expect,
  }) => {
    const { session, agent, events } = setup();
    session.send(send('msg-1', 'use:add_folders {"folders":["/work/api"]}'));
    const running = session.run(
      create(StartSchema, { permissionMode: 'default', tools: [addFolders] }),
    );
    await waitFor(() => requests(events).length === 1);
    session.decide(
      create(PermissionDecisionSchema, { requestId: requestIds(events)[0] ?? '', allow: false }),
    );
    await waitFor(() => agent.toolResults.length === 1);
    session.stop();
    await running;

    expect(agent.toolResults).toEqual([expect.stringMatching(/^refused: /)]);
    expect(invocations(events)).toEqual([]);
  });

  it('leaves a tool that follows the permission mode to the checks of the auto mode', async ({
    expect,
  }) => {
    const { session, agent } = setup();
    session.stop();
    await session.run(
      create(StartSchema, { permissionMode: 'auto', tools: [setTitle, addFolders] }),
    );
    const alone = setup();
    alone.session.stop();
    await alone.session.run(create(StartSchema, { permissionMode: 'auto', tools: [addFolders] }));

    expect(agent.options).toMatchObject({ permissionMode: 'auto' });
    expect(agent.options?.allowedTools).toEqual(['mcp__hubloo__set_title']);
    expect(alone.agent.options?.allowedTools ?? []).toEqual([]);
    expect(alone.agent.options?.mcpServers).toHaveProperty('hubloo');
  });

  it('offers no server when Start gives no tool', async ({ expect }) => {
    const { session, agent } = setup();
    session.stop();

    await session.run(create(StartSchema));

    expect(agent.options).not.toHaveProperty('mcpServers');
    expect(agent.options).not.toHaveProperty('allowedTools');
  });

  it('fails when the input of a tool is not an object', async ({ expect }) => {
    const { session, events } = setup();
    session.stop();

    await session.run(
      create(StartSchema, {
        tools: [{ name: 'bad', inputSchemaJson: '{"type":"string"}' }],
      }),
    );

    const exited = events.at(-1)?.event;
    expect(exited?.case === 'exited' && exited.value).toMatchObject({
      reason: 'failed',
      error: 'the input of the tool bad is not an object',
    });
  });

  it('has the service run a tool and gives its answer to the agent', async ({ expect }) => {
    const { session, agent, events } = setup();
    session.send(send('msg-1', 'call:set_title {"title":"Fix the login"}'));
    session.send(send('msg-2', 'call:set_title {"title":""}'));
    const running = session.run(create(StartSchema, { tools: [setTitle] }));

    await waitFor(() => invocations(events).length === 1);
    const first = invocations(events)[0];
    expect(first).toMatchObject({ name: 'set_title', inputJson: '{"title":"Fix the login"}' });
    const invocationId = first?.invocationId ?? '';
    session.answer(create(ToolResultSchema, { invocationId, outputText: 'Titled.' }));
    session.answer(create(ToolResultSchema, { invocationId, outputText: 'Again.' }));
    await waitFor(() => invocations(events).length === 2);
    session.answer(
      create(ToolResultSchema, {
        invocationId: invocations(events)[1]?.invocationId ?? '',
        outputText: 'the title is empty',
        isError: true,
      }),
    );
    session.stop();
    await running;

    expect(agent.toolResults).toEqual([
      { content: [{ type: 'text', text: 'Titled.' }], isError: false },
      { content: [{ type: 'text', text: 'the title is empty' }], isError: true },
    ]);
  });

  it('refuses an input that does not match the schema of the tool', async ({ expect }) => {
    const { session, agent, events } = setup();
    session.send(send('msg-1', 'call:set_title {"pinned":true}'));
    session.stop();

    await session.run(create(StartSchema, { tools: [setTitle] }));

    expect(invocations(events)).toEqual([]);
    expect(agent.toolResults[0]).toMatchObject({ isError: true });
  });

  it('answers with an error when the service does not answer in time', async ({ expect }) => {
    const { session, agent, events } = setup({ toolTimeout: 5 });
    session.send(send('msg-1', 'call:set_title {"title":"Late"}'));
    const running = session.run(create(StartSchema, { tools: [setTitle] }));

    await waitFor(() => agent.toolResults.length === 1);
    session.stop();
    await running;
    session.answer(
      create(ToolResultSchema, { invocationId: invocations(events)[0]?.invocationId ?? '' }),
    );

    expect(agent.toolResults).toEqual([
      {
        content: [{ type: 'text', text: 'the service did not answer within 5 ms' }],
        isError: true,
      },
    ]);
  });

  it('a tool that waits for the user is never timed out', async ({ expect }) => {
    const { session, agent, events } = setup({ toolTimeout: 5 });
    session.send(send('msg-1', 'call:ask {}'));
    const running = session.run(create(StartSchema, { tools: [ask] }));

    await waitFor(() => invocations(events).length === 1);
    await new Promise((resolve) => setTimeout(resolve, 50));
    const pending = [...agent.toolResults];
    session.answer(
      create(ToolResultSchema, {
        invocationId: invocations(events)[0]?.invocationId ?? '',
        outputText: 'Approved.',
      }),
    );
    await waitFor(() => agent.toolResults.length === 1);
    session.stop();
    await running;

    expect(pending).toEqual([]);
    expect(agent.toolResults).toEqual([
      { content: [{ type: 'text', text: 'Approved.' }], isError: false },
    ]);
    const server = agent.options?.mcpServers?.['hubloo'] as
      | { timeout?: number; disableAutoBackground?: boolean }
      | undefined;
    expect(server?.timeout).toBeGreaterThanOrEqual(24 * 60 * 60 * 1000);
    expect(server?.disableAutoBackground).toBe(true);
  });

  it('an aborted call is told to the service and its late result ignored', async ({ expect }) => {
    const { session, agent, events } = setup();
    session.send(send('msg-1', 'call:ask {}'));
    const running = session.run(create(StartSchema, { tools: [ask] }));

    await waitFor(() => invocations(events).length === 1);
    agent.toolAborts[0]?.abort();
    await waitFor(() => cancellations(events).length === 1);
    const invocationId = invocations(events)[0]?.invocationId ?? '';
    const told = events.length;
    session.answer(create(ToolResultSchema, { invocationId, outputText: 'Approved.' }));
    const afterAnswer = events.length;
    session.stop();
    await running;

    expect(cancellations(events)).toEqual([invocationId]);
    expect(afterAnswer).toBe(told);
    expect(agent.toolResults).toEqual(['aborted']);
  });

  it('tells the service of a call aborted before it ran, and never runs it', async ({ expect }) => {
    const { session, agent, events } = setup();
    session.send(send('msg-1', 'call!:ask {}'));
    const running = session.run(create(StartSchema, { tools: [ask] }));

    await waitFor(() => agent.toolResults.length === 1);
    session.stop();
    await running;

    expect(invocations(events)).toEqual([]);
    expect(cancellations(events)).toEqual(['inv_1']);
    expect(agent.toolResults).toEqual(['aborted']);
  });

  it('ends a call that waits for the user when the session stops', async ({ expect }) => {
    const { session, agent, events } = setup({ toolTimeout: 5 });
    session.send(send('msg-1', 'call:ask {}'));
    const running = session.run(create(StartSchema, { tools: [ask] }));

    await waitFor(() => invocations(events).length === 1);
    session.stop();
    await running;

    expect(agent.toolResults).toEqual([
      { content: [{ type: 'text', text: 'the session stopped' }], isError: true },
    ]);
    expect(cancellations(events)).toEqual([]);
  });

  it('stops waiting for a permission the agent cancels', async ({ expect }) => {
    const { session, agent, events } = setup();
    session.send(send('msg-1', 'tool:Bash'));
    const running = session.run(create(StartSchema));

    await waitFor(() => agent.aborts.length === 1);
    agent.aborts[0]?.abort();
    session.stop();
    await running;

    const requestId = events.flatMap((event) =>
      event.event.case === 'permissionRequest' ? [event.event.value.requestId] : [],
    )[0];
    const cancelled = events.find((event) => event.event.case === 'permissionCancelled')?.event;
    expect(cancelled?.case === 'permissionCancelled' && cancelled.value.requestId).toBe(requestId);
    expect(agent.permissions).toEqual([{ behavior: 'deny', message: 'cancelled by the agent' }]);
  });

  it('asks nothing for a request the agent already cancelled', async ({ expect }) => {
    const { session, agent, events } = setup();
    session.send(send('msg-1', 'tool:Bash!'));
    session.stop();

    await session.run(create(StartSchema));

    expect(events.map((event) => event.event.case)).not.toContain('permissionRequest');
    expect(agent.permissions).toEqual([{ behavior: 'deny', message: 'cancelled by the agent' }]);
  });

  it('fails the calls of tools when the session stops', async ({ expect }) => {
    const { session, agent, events } = setup();
    session.send(send('msg-1', 'call:set_title {"title":"Waiting"}'));
    session.send(send('msg-2', 'call:set_title {"title":"Too late"}'));
    const running = session.run(create(StartSchema, { tools: [setTitle] }));

    await waitFor(() => invocations(events).length === 1);
    session.stop();
    await running;

    const stopped = { content: [{ type: 'text', text: 'the session stopped' }], isError: true };
    expect(agent.toolResults).toEqual([stopped, stopped]);
    expect(invocations(events)).toHaveLength(1);
  });

  it('refuses the pending and later permissions when the session stops', async ({ expect }) => {
    const { session, agent, events } = setup();
    session.send(send('msg-1', 'tool:Bash'));
    session.send(send('msg-2', 'tool:Edit'));
    const running = session.run(create(StartSchema));

    await waitFor(() => events.some((event) => event.event.case === 'permissionRequest'));
    session.stop();
    await running;

    const stopped = { behavior: 'deny', message: 'the session stopped', interrupt: true };
    expect(agent.permissions).toEqual([stopped, stopped]);
    const requests = events.flatMap((event) =>
      event.event.case === 'permissionRequest' ? [event.event.value.requestId] : [],
    );
    const cancelled = events.flatMap((event) =>
      event.event.case === 'permissionCancelled' ? [event.event.value.requestId] : [],
    );
    expect(requests).toHaveLength(1);
    expect(cancelled).toEqual(requests);
  });

  it('closes an agent that does not stop once the service is gone', async ({ expect }) => {
    const { session, agent, events } = setup({ closeGrace: 5 }, { lingers: true });
    const running = session.run(create(StartSchema));

    await session.end();
    await running;

    expect(agent.closes).toBe(1);
    expect(events.at(-1)?.event.case).toBe('exited');
  });

  it('interrupts the turn under way once the service is gone, and ends at once', async ({
    expect,
  }) => {
    const { session, agent, events } = setup({ closeGrace: 60_000 }, { worksOn: 'long' });
    session.send(send('msg-1', 'long'));
    const running = session.run(create(StartSchema));
    await waitFor(() => agent.received.length === 1);

    const started = performance.now();
    await session.end();
    await running;

    expect(performance.now() - started).toBeLessThan(1000);
    expect(agent.interrupts).toBe(1);
    expect(agent.closes).toBe(0);
    const exited = events.at(-1)?.event;
    expect(exited?.case === 'exited' && exited.value).toMatchObject({ reason: 'done', error: '' });
  });

  it('gives none of the messages held once the service is gone', async ({ expect }) => {
    const { session, agent, events } = setup({ closeGrace: 60_000 }, { worksOn: 'long' });
    session.send(send('msg-1', 'long'));
    session.send(send('msg-2', 'next'));
    const running = session.run(create(StartSchema));
    await waitFor(() => agent.received.length === 1);

    await session.end();
    await running;

    expect(agent.received.map((message) => message.uuid)).toEqual(['msg-1']);
    expect(agent.interrupts).toBe(1);
    const exited = events.at(-1)?.event;
    expect(exited?.case === 'exited' && exited.value).toMatchObject({ reason: 'done', error: '' });
  });

  it('closes an agent that cannot be interrupted once the grace is over', async ({ expect }) => {
    const { session, agent } = setup({ closeGrace: 5 }, { worksOn: 'long', failControls: true });
    session.send(send('msg-1', 'long'));
    const running = session.run(create(StartSchema));
    await waitFor(() => agent.received.length === 1);

    await session.end();
    await running;

    expect(agent.interrupts).toBe(1);
    expect(agent.closes).toBe(1);
  });

  it('leaves an agent that stops within the grace', async ({ expect }) => {
    const { session, agent } = setup({ closeGrace: 1000 });
    void session.run(create(StartSchema));

    await session.end();
    await session.end();

    expect(agent.closes).toBe(0);
  });

  it('ends at once when the agent never started', async ({ expect }) => {
    const { session, events } = setup();

    await session.end();

    expect(events).toEqual([]);
  });
});
