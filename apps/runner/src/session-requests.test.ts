import { create } from '@bufbuild/protobuf';
import { describe, it } from 'vitest';

import {
  type Event,
  ForkSchema,
  PermissionDecisionSchema,
  type Reply,
  RewindMode,
  RewindSchema,
  SendSchema,
  StartSchema,
  WithdrawSchema,
} from './gen/hubloo/runner/v1/runner_pb.js';
import { AgentSession, type SessionTiming } from './session.js';
import { type FakeBehaviour, fakeQuery } from './testing/fake-query.js';

function setup(
  behaviour?: FakeBehaviour,
  timing?: SessionTiming,
  environment: Record<string, string | undefined> = {},
) {
  const { sdk, agent } = fakeQuery(behaviour);
  const events: Event[] = [];
  const logs: string[] = [];
  const session = new AgentSession(
    sdk,
    (event) => events.push(event),
    environment,
    timing,
    (line) => logs.push(line),
  );
  return { session, agent, events, logs };
}

const send = (id: string, text: string) => create(SendSchema, { id, text });

const rewind = (requestId: string, messageId: string, mode: RewindMode) =>
  create(RewindSchema, { requestId, messageId, mode });

const withdraw = (requestId: string, messageId: string) =>
  create(WithdrawSchema, { requestId, messageId });

const replies = (events: Event[]): Reply[] =>
  events.flatMap((event) => (event.event.case === 'reply' ? [event.event.value] : []));

const reply = (events: Event[], requestId: string): Reply | undefined =>
  replies(events).find((candidate) => candidate.requestId === requestId);

const answers = (events: Event[]): string[] =>
  events.flatMap((event) => {
    if (event.event.case !== 'agentMessage') {
      return [];
    }
    const message = JSON.parse(event.event.value.json) as {
      type: string;
      message?: { content: { text: string }[] };
    };
    return message.type === 'assistant' ? (message.message?.content.map((c) => c.text) ?? []) : [];
  });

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

/** Starts a session in /work whose agent has answered the messages of texts, m1, m2… */
async function conversation(
  texts: string[],
  behaviour?: FakeBehaviour,
  timing?: SessionTiming,
  sessionId = '',
) {
  const context = setup(behaviour, timing);
  for (const [index, text] of texts.entries()) {
    context.session.send(send(`m${String(index + 1)}`, text));
  }
  const running = context.session.run(create(StartSchema, { cwd: '/work', sessionId }));
  await waitFor(() => answers(context.events).length === texts.length);
  return { ...context, running };
}

describe.concurrent('the model of an agent that resumes its conversation', () => {
  /** A machine whose settings name opus[1m], with a conversation that last ran Sonnet. */
  const resumed: FakeBehaviour = {
    conversationModel: 'claude-sonnet-5-5',
    settings: { applied: { effort: 'xhigh' }, effective: { model: 'opus[1m]' } },
  };

  it('is the one the settings name, for a session that names none', async ({ expect }) => {
    const { session, agent, events } = setup(resumed);
    const running = session.run(create(StartSchema, { cwd: '/work', resume: 'sess-1' }));
    session.send(send('m1', 'hello'));
    await waitFor(() => answers(events).length === 1);

    await session.listModels('req-1');
    session.stop();
    await running;

    expect(agent.models).toEqual(['opus[1m]']);
    expect(agent.turnModels, 'the first message runs it, not the model resumed').toEqual([
      'opus[1m]',
    ]);
    const answer = reply(events, 'req-1');
    expect(answer?.result.case === 'models' && answer.result.value.appliedModel).toBe('opus[1m]');
  });

  /** Resumes sess-1 with start, sends a message and waits for its answer, then stops. */
  async function resume(context: ReturnType<typeof setup>, start = create(StartSchema)) {
    const running = context.session.run(
      create(StartSchema, { ...start, cwd: '/work', resume: 'sess-1' }),
    );
    context.session.send(send('m1', 'hello'));
    await waitFor(() => answers(context.events).length === 1);
    context.session.stop();
    await running;
  }

  it('is the default of the account when the settings name none', async ({ expect }) => {
    const context = setup({ ...resumed, settings: { applied: {}, effective: {} } });

    await resume(context);

    expect(context.agent.models, 'as a new agent of the machine runs').toEqual(['default']);
    expect(context.agent.turnModels).toEqual(['default']);
  });

  it('is the one the session names, as it resumed', async ({ expect }) => {
    const context = setup(resumed);

    await resume(context, create(StartSchema, { model: 'sonnet' }));

    expect(context.agent.models).toEqual([]);
    expect(context.agent.turnModels).toEqual(['sonnet']);
  });

  it('is the one the environment names, which Claude Code reads as it resumes', async ({
    expect,
  }) => {
    const ofTheRunner = setup(resumed, {}, { ANTHROPIC_MODEL: 'haiku' });
    const ofTheSession = setup(resumed);
    const empty = setup(resumed, {}, { ANTHROPIC_MODEL: '' });

    await resume(ofTheRunner);
    await resume(ofTheSession, create(StartSchema, { env: { ANTHROPIC_MODEL: 'haiku' } }));
    await resume(empty);

    expect(ofTheRunner.agent.models, 'the settings never override the environment').toEqual([]);
    expect(ofTheSession.agent.models).toEqual([]);
    expect(empty.agent.models, 'an empty variable names no model').toEqual(['opus[1m]']);
  });

  it('goes on with the model resumed when the agent tells its settings too late', async ({
    expect,
  }) => {
    const context = setup({ ...resumed, settings: 'stalls' }, { followTimeout: 20 });

    await resume(context);

    expect(context.agent.models).toEqual([]);
    expect(context.agent.turnModels, 'the message waits no longer').toEqual(['claude-sonnet-5-5']);
    expect(context.logs).toEqual([
      'the resumed agent told no settings within 20 ms: it keeps the model it resumed',
    ]);
  });

  it('goes on when the agent takes the model too late, or refuses it', async ({ expect }) => {
    const stalled = setup({ ...resumed, setModel: 'stalls' }, { followTimeout: 20 });
    const refused = setup({ ...resumed, setModel: 'refuses' });

    await resume(stalled);
    await resume(refused);

    expect(stalled.agent.turnModels).toEqual(['claude-sonnet-5-5']);
    expect(stalled.logs).toEqual([
      'the resumed agent took no model within 20 ms: it keeps the model it resumed',
    ]);
    expect(refused.agent.turnModels).toEqual(['claude-sonnet-5-5']);
    expect(refused.logs).toEqual([
      'the resumed agent refused the model of the machine: it keeps the model it resumed',
    ]);
  });

  it('takes the model the session changes to after the one of the settings', async ({ expect }) => {
    const { session, agent, events } = setup(resumed);
    const running = session.run(create(StartSchema, { cwd: '/work', resume: 'sess-1' }));

    await session.setModel('haiku');
    session.send(send('m1', 'hello'));
    await waitFor(() => answers(events).length === 1);
    session.stop();
    await running;

    expect(agent.models).toEqual(['opus[1m]', 'haiku']);
    expect(agent.turnModels).toEqual(['haiku']);
  });

  it('stays the one resumed when the agent cannot tell its settings', async ({ expect }) => {
    const { session, agent, events } = setup({ ...resumed, failControls: true });
    const running = session.run(create(StartSchema, { cwd: '/work', resume: 'sess-1' }));

    session.send(send('m1', 'hello'));
    await waitFor(() => answers(events).length === 1);
    session.stop();
    await running;

    expect(agent.turnModels, 'the message still goes').toEqual(['claude-sonnet-5-5']);
  });
});

describe.concurrent('the compaction of an idle agent', () => {
  const told = (events: Event[]) =>
    events.flatMap((event) => (event.event.case === 'idleCompaction' ? [event.event.value] : []));

  /**
   * Runs an agent that tells settings, in a runner of environment, given startEnvironment, through
   * one message, and returns what the runner told of the compaction of the agent while idle.
   */
  async function compaction(
    settings: unknown,
    environment: Record<string, string> = {},
    startEnvironment: Record<string, string> = {},
  ) {
    const { session, events } = setup({ settings }, undefined, environment);
    const running = session.run(create(StartSchema, { cwd: '/work', env: startEnvironment }));
    session.send(send('m1', 'hello'));
    await waitFor(() => answers(events).length === 1);
    session.stop();
    await running;
    return told(events).map(({ allowed, minTokens }) => ({ allowed, minTokens }));
  }

  it('is allowed once the agent tells settings that keep it on', async ({ expect }) => {
    expect(await compaction({ effective: {} })).toEqual([{ allowed: true, minTokens: 200_000n }]);
    expect(
      await compaction({ effective: { autoCompactEnabled: true, idleCompaction: true } }),
    ).toEqual([{ allowed: true, minTokens: 200_000n }]);
  });

  it('is refused by settings that turn off idle or automatic compaction', async ({ expect }) => {
    expect(await compaction({ effective: { idleCompaction: false } })).toEqual([
      { allowed: false, minTokens: 200_000n },
    ]);
    expect(await compaction({ effective: { autoCompactEnabled: false } })).toEqual([
      { allowed: false, minTokens: 200_000n },
    ]);
  });

  it('is refused by an environment that turns off compaction', async ({ expect }) => {
    const settings = { effective: {} };
    expect(await compaction(settings, { DISABLE_COMPACT: ' Yes ' })).toEqual([
      { allowed: false, minTokens: 200_000n },
    ]);
    expect(await compaction(settings, {}, { DISABLE_AUTO_COMPACT: '1' })).toEqual([
      { allowed: false, minTokens: 200_000n },
    ]);
    expect(await compaction(settings, { DISABLE_COMPACT: '0' })).toEqual([
      { allowed: true, minTokens: 200_000n },
    ]);
  });

  it('takes the env of the settings over the environment', async ({ expect }) => {
    expect(await compaction({ effective: { env: { DISABLE_AUTO_COMPACT: '1' } } })).toEqual([
      { allowed: false, minTokens: 200_000n },
    ]);
    expect(
      await compaction(
        {
          effective: {
            env: { DISABLE_COMPACT: 'false', CLAUDE_CODE_IDLE_COMPACT_MIN_TOKENS: '300000' },
          },
        },
        { DISABLE_COMPACT: '1' },
        { CLAUDE_CODE_IDLE_COMPACT_MIN_TOKENS: '150000' },
      ),
    ).toEqual([{ allowed: true, minTokens: 300_000n }]);
  });

  it('takes the fewest tokens of the environment, 100,000 at least', async ({ expect }) => {
    const settings = { effective: {} };
    const tokens = async (value: string) => {
      const [first] = await compaction(
        settings,
        {},
        { CLAUDE_CODE_IDLE_COMPACT_MIN_TOKENS: value },
      );
      return first?.minTokens;
    };
    expect(await tokens('350000')).toBe(350_000n);
    expect(await tokens('5000'), 'below the floor').toBe(100_000n);
    expect(await tokens('lots'), 'no number').toBe(200_000n);
    expect(await tokens('0'), 'no token').toBe(200_000n);
    expect(await tokens('1.5'), 'not whole').toBe(200_000n);
    expect(await tokens(''), 'empty').toBe(200_000n);
  });

  it('says nothing for an agent that tells no settings', async ({ expect }) => {
    expect(await compaction('refused')).toEqual([]);
    const { session, events } = setup();
    const running = session.run(create(StartSchema, { cwd: '/work' }));
    session.send(send('m1', 'hello'));
    await waitFor(() => answers(events).length === 1);
    session.stop();
    await running;
    expect(told(events), 'an agent that serves no settings').toEqual([]);
  });
});

describe.concurrent('the requests of AgentSession', () => {
  it('replies with the model and the effort the agent runs with', async ({ expect }) => {
    const { session, events, running } = await conversation([], {
      models: [{ value: 'opus', displayName: 'Opus', description: '' }],
      settings: {
        applied: { model: 'claude-opus-5-5', effort: 'medium', ultracode: false },
        effective: { model: 'opus[1m]', effortLevel: 'xhigh' },
      },
    });

    await session.listModels('req-1');
    session.stop();
    await running;

    const answer = reply(events, 'req-1');
    expect(answer?.result.case === 'models' && answer.result.value.appliedModel).toBe(
      'claude-opus-5-5',
    );
    expect(answer?.result.case === 'models' && answer.result.value.appliedEffort).toBe('medium');
    expect(answer?.result.case === 'models' && answer.result.value.configuredModel).toBe(
      'opus[1m]',
    );
  });

  it('leaves the model and the effort applied empty when the agent does not say', async ({
    expect,
  }) => {
    for (const settings of [
      undefined,
      'refused',
      { applied: { model: 3, effort: false } },
      'x'.length,
    ]) {
      const { session, events, running } = await conversation([], { models: [], settings });

      await session.listModels('req-1');
      session.stop();
      await running;

      const answer = reply(events, 'req-1');
      expect(answer?.error).toBe('');
      expect(answer?.result.case === 'models' && answer.result.value.appliedModel).toBe('');
      expect(answer?.result.case === 'models' && answer.result.value.appliedEffort).toBe('');
      expect(answer?.result.case === 'models' && answer.result.value.configuredModel).toBe('');
    }
  });

  it('replies with the models the agent can run', async ({ expect }) => {
    const { session, events, running } = await conversation([], {
      models: [
        {
          value: 'opus',
          resolvedModel: 'claude-opus-5-5',
          displayName: 'Opus',
          description: 'The most capable',
          supportedEffortLevels: ['high', 'max'],
          supportsFastMode: true,
          supportsAutoMode: true,
        },
        { value: 'claude-haiku-5-5', displayName: 'Haiku 5.5', description: 'Fast' },
      ],
    });

    await session.listModels('req-1');
    session.stop();
    await running;

    const answer = reply(events, 'req-1');
    expect(answer?.error).toBe('');
    expect(answer?.result.case === 'models' && answer.result.value.models).toMatchObject([
      {
        value: 'opus',
        resolvedModel: 'claude-opus-5-5',
        displayName: 'Opus',
        description: 'The most capable',
        effortLevels: ['high', 'max'],
        supportsFastMode: true,
        supportsAutoMode: true,
      },
      {
        value: 'claude-haiku-5-5',
        resolvedModel: '',
        effortLevels: [],
        supportsFastMode: false,
        supportsAutoMode: false,
      },
    ]);
  });

  it('replies with the commands, telling the skills and the commands of the terminal', async ({
    expect,
  }) => {
    const { session, events, running } = await conversation(['hello'], {
      init: { skills: ['pdf'], terminal_slash_commands: ['exit'] },
      commands: [
        { name: 'pdf', description: 'Reads a PDF', argumentHint: '<file>' },
        {
          name: 'usage',
          description: 'Shows the usage',
          argumentHint: '',
          aliases: ['cost'],
          builtin: true,
        },
        { name: 'exit', description: 'Leaves', argumentHint: '', builtin: true },
      ],
    });

    await session.listCommands('req-1');
    session.stop();
    await running;

    const answer = reply(events, 'req-1');
    expect(answer?.result.case === 'commands' && answer.result.value.commands).toMatchObject([
      { name: 'pdf', argumentHint: '<file>', aliases: [], builtin: false, skill: true },
      { name: 'usage', aliases: ['cost'], builtin: true, skill: false, terminalOnly: false },
      { name: 'exit', builtin: true, skill: false, terminalOnly: true },
    ]);
  });

  it('asks an agent aside what an agent that ran no turn has not announced', async ({ expect }) => {
    const announcing: FakeBehaviour = {
      announces: { skills: ['pdf'], terminal_slash_commands: ['exit'] },
      commands: [
        { name: 'pdf', description: 'Reads a PDF', argumentHint: '<file>' },
        { name: 'exit', description: 'Leaves', argumentHint: '', builtin: true },
      ],
    };
    const listed = [
      { name: 'pdf', skill: true, terminalOnly: false },
      { name: 'exit', skill: false, terminalOnly: true },
    ];
    const idle = setup(announcing);
    const running = idle.session.run(
      create(StartSchema, { cwd: '/work', sessionId: 'ses-1', tools: [{ name: 'set_title' }] }),
    );

    await idle.session.listCommands('req-1');
    await idle.session.listCommands('req-2');
    idle.session.send(send('m1', 'hello'));
    await waitFor(() => answers(idle.events).length === 1);
    idle.session.stop();
    await running;

    for (const requestId of ['req-1', 'req-2']) {
      const answer = reply(idle.events, requestId);
      expect(answer?.result.case === 'commands' && answer.result.value.commands).toMatchObject(
        listed,
      );
    }
    expect(idle.agent.starts).toHaveLength(2);
    const aside = idle.agent.starts[1];
    expect(aside).toMatchObject({ cwd: '/work', persistSession: false });
    expect(aside).not.toHaveProperty('sessionId');
    expect(aside).not.toHaveProperty('resume');
    expect(aside).not.toHaveProperty('mcpServers');
    expect(aside).not.toHaveProperty('canUseTool');
    expect(aside).not.toHaveProperty('hooks');
    expect(idle.agent.closes).toBe(1);
    expect(idle.agent.received.map((message) => message.message.content)).toEqual([
      '/cost',
      'hello',
    ]);

    const turned = await conversation(['hello'], announcing);
    await turned.session.listCommands('req-3');
    turned.session.stop();
    await turned.running;

    const answer = reply(turned.events, 'req-3');
    expect(answer?.result.case === 'commands' && answer.result.value.commands).toMatchObject(
      listed,
    );
    expect(turned.agent.starts).toHaveLength(1);
  });

  it('keeps the guard of Colony on an agent that takes over, not on the agent aside, which runs no tool', async ({
    expect,
  }) => {
    const { session, agent, events } = setup(
      {
        announces: { skills: ['pdf'] },
        commands: [{ name: 'pdf', description: 'Reads a PDF', argumentHint: '' }],
      },
      undefined,
      { HUBLOO_COLONY_ENVIRONMENT: 'fix-login' },
    );
    const running = session.run(create(StartSchema, { cwd: '/work' }));

    await session.listCommands('req-1');
    session.send(send('m1', 'one'));
    session.send(send('m2', 'two'));
    await waitFor(() => answers(events).length === 2);
    await session.rewind(rewind('req-2', 'm2', RewindMode.CONVERSATION));
    session.stop();
    await running;

    const guarded = (index: number) =>
      agent.starts[index]?.hooks?.PreToolUse?.map((matcher) => matcher.matcher);
    expect(reply(events, 'req-2')?.error).toBe('');
    expect(agent.starts).toHaveLength(3);
    expect(guarded(0)).toEqual(['Bash|Monitor']);
    expect(agent.starts[1]).not.toHaveProperty('hooks');
    expect(agent.starts[2]).toMatchObject({ resume: 'fake-1' });
    expect(guarded(2)).toEqual(['Bash|Monitor']);
  });

  it('asks one agent aside for the requests that wait meanwhile, without the hooks', async ({
    expect,
  }) => {
    const { session, agent, events } = setup({
      announces: { skills: ['pdf'] },
      commands: [{ name: 'pdf', description: 'Reads a PDF', argumentHint: '' }],
    });
    const running = session.run(
      create(StartSchema, { cwd: '/work', claudeSettingsJson: '{"model":"opus"}' }),
    );

    await Promise.all([session.listCommands('req-1'), session.listCommands('req-2')]);
    session.stop();
    await running;

    expect(agent.starts).toHaveLength(2);
    expect(agent.starts[1]?.settings).toEqual({ model: 'opus', disableAllHooks: true });
    for (const requestId of ['req-1', 'req-2']) {
      const answer = reply(events, requestId);
      expect(answer?.result.case === 'commands' && answer.result.value.commands).toMatchObject([
        { name: 'pdf', skill: true },
      ]);
    }
  });

  it('keeps what a program plugs into the agent off the agent aside', async ({ expect }) => {
    const hooks = { SessionStart: [{ hooks: [{ type: 'command', command: '/bin/remember' }] }] };
    const { session, agent } = setup({
      announces: { skills: ['pdf'] },
      commands: [{ name: 'pdf', description: 'Reads a PDF', argumentHint: '' }],
    });
    const running = session.run(
      create(StartSchema, {
        cwd: '/work',
        plug: {
          hooksJson: JSON.stringify(hooks),
          mcpServersJson: JSON.stringify({ remember: { command: '/bin/remember' } }),
        },
      }),
    );

    await session.listCommands('req-1');
    session.stop();
    await running;

    expect(agent.starts).toHaveLength(2);
    expect(agent.starts[0]).toHaveProperty('mcpServers.remember');
    expect(agent.starts[1]?.settings).toEqual({ hooks, disableAllHooks: true });
    expect(agent.starts[1]).not.toHaveProperty('mcpServers');
  });

  it('lists the commands as they are when the agent aside fails or is late', async ({ expect }) => {
    for (const behaviour of [{ failsOn: '/cost' }, { stallsOn: '/cost' }]) {
      const { sdk, agent } = fakeQuery({
        ...behaviour,
        commands: [{ name: 'pdf', description: 'Reads a PDF', argumentHint: '' }],
      });
      const events: Event[] = [];
      const session = new AgentSession(
        sdk,
        (event) => events.push(event),
        {},
        {
          announceTimeout: 20,
        },
      );
      const running = session.run(create(StartSchema, { cwd: '/work' }));

      await session.listCommands('req-1');
      session.stop();
      await running;

      const answer = reply(events, 'req-1');
      expect(answer?.error).toBe('');
      expect(answer?.result.case === 'commands' && answer.result.value.commands).toMatchObject([
        { name: 'pdf', skill: false, terminalOnly: false },
      ]);
      expect(agent.closes).toBe(1);
    }
  });

  it('lists the commands as they are when the agent aside announces nothing', async ({
    expect,
  }) => {
    const { session, events } = setup({
      commands: [{ name: 'pdf', description: 'Reads a PDF', argumentHint: '<file>' }],
    });
    const running = session.run(create(StartSchema, { cwd: '/work' }));

    await session.listCommands('req-1');
    session.stop();
    await running;

    const answer = reply(events, 'req-1');
    expect(answer?.result.case === 'commands' && answer.result.value.commands).toMatchObject([
      { name: 'pdf', skill: false, terminalOnly: false },
    ]);
  });

  it('replies with an error when the agent has not started or refuses', async ({ expect }) => {
    const idle = setup();
    await idle.session.listModels('req-1');
    await idle.session.listCommands('req-2');
    await idle.session.rewind(rewind('req-3', 'm1', RewindMode.CODE));
    await idle.session.fork(create(ForkSchema, { requestId: 'req-4', messageId: 'm1' }));

    expect(replies(idle.events)).toMatchObject([
      { requestId: 'req-1', error: 'the agent has not started', result: { case: undefined } },
      { requestId: 'req-2', error: 'the agent has not started' },
      { requestId: 'req-3', error: 'the agent has not started' },
      { requestId: 'req-4', error: 'the agent has no session yet' },
    ]);

    const refusing = await conversation([], { failControls: true });
    await refusing.session.listModels('req-5');
    refusing.session.stop();
    await refusing.running;

    expect(reply(refusing.events, 'req-5')?.error).toBe('the agent has exited');
  });

  it('rewinds the files only, and the conversation goes on', async ({ expect }) => {
    const { session, agent, events, running } = await conversation(['one', 'two']);

    await session.rewind(rewind('req-1', 'm2', RewindMode.CODE));
    session.send(send('m3', 'three'));
    session.stop();
    await running;

    expect(agent.rewinds).toEqual(['m2']);
    expect(agent.starts).toHaveLength(1);
    const answer = reply(events, 'req-1');
    expect(answer?.result.case === 'rewound' && answer.result.value).toMatchObject({
      filesChanged: ['src/a.ts'],
      insertions: 3,
      deletions: 1,
    });
    expect(answers(events)).toEqual(['echo one', 'echo two', 'echo three']);
  });

  it('says why the files cannot be rewound', async ({ expect }) => {
    for (const [result, error] of [
      [{ canRewind: false, error: 'no checkpoint for m1' }, 'no checkpoint for m1'],
      [{ canRewind: false }, 'the files cannot be rewound'],
    ] as const) {
      const { session, events, running } = await conversation(['one'], { rewind: result });

      await session.rewind(rewind('req-1', 'm1', RewindMode.CONVERSATION_AND_CODE));
      session.stop();
      await running;

      expect(reply(events, 'req-1')?.error).toBe(error);
    }
  });

  it('says what the rewind changed, from its preview unless it tells itself', async ({
    expect,
  }) => {
    const told = await conversation(['one'], {
      applied: { canRewind: true, filesChanged: ['src/b.ts'], insertions: 2, skippedLinks: 1 },
    });
    await told.session.rewind(rewind('req-1', 'm1', RewindMode.CODE));
    told.session.stop();
    await told.running;
    const answer = reply(told.events, 'req-1');
    expect(answer?.result.case === 'rewound' && answer.result.value).toMatchObject({
      filesChanged: ['src/b.ts'],
      insertions: 2,
      deletions: 0,
      skippedLinks: 1,
    });

    const refused = await conversation(['one'], {
      applied: { canRewind: false, error: 'a backup is missing' },
    });
    await refused.session.rewind(rewind('req-2', 'm1', RewindMode.CODE));
    refused.session.stop();
    await refused.running;
    expect(reply(refused.events, 'req-2')?.error).toBe('a backup is missing');

    const silent = await conversation(['one'], { applied: { canRewind: false } });
    await silent.session.rewind(rewind('req-4', 'm1', RewindMode.CODE));
    silent.session.stop();
    await silent.running;
    expect(reply(silent.events, 'req-4')?.error).toBe('the files cannot be rewound');
  });

  it('rewinds before the first copy of a message given again', async ({ expect }) => {
    const { session, agent, events, running } = await conversation(['one', 'two']);
    session.send(send('k2', 'two'));
    await waitFor(() => answers(events).length === 3);

    await session.rewind(
      create(RewindSchema, {
        requestId: 'req-1',
        messageId: 'm2',
        againMessageId: 'k2',
        mode: RewindMode.CONVERSATION,
      }),
    );
    session.stop();
    await running;

    expect(reply(events, 'req-1')?.error).toBe('');
    expect(agent.starts[1]).toMatchObject({ resume: 'fake-1', resumeSessionAt: 'fake-1-a1' });
  });

  it('resumes the conversation before the message in a new agent', async ({ expect }) => {
    const { session, agent, events, running } = await conversation(['one', 'two']);
    await session.setPermissionMode('plan');
    await session.setModel('claude-haiku-5-5');

    await session.rewind(rewind('req-1', 'm2', RewindMode.CONVERSATION));
    session.send(send('m3', 'again'));
    await waitFor(() => answers(events).length === 3);
    session.stop();
    await running;

    expect(agent.rewinds).toEqual([]);
    expect(agent.interrupts).toBe(0);
    expect(agent.starts).toHaveLength(2);
    expect(agent.starts[1]).toMatchObject({
      cwd: '/work',
      resume: 'fake-1',
      resumeSessionAt: 'fake-1-a1',
      permissionMode: 'plan',
      model: 'claude-haiku-5-5',
      enableFileCheckpointing: true,
    });
    expect(agent.starts[1]?.hooks?.PostToolUse).toHaveLength(1);
    expect(reply(events, 'req-1')).toMatchObject({
      error: '',
      result: { case: 'rewound', value: { filesChanged: [] } },
    });
    expect(agent.transcripts.get('fake-1')?.map((message) => message.uuid)).toEqual([
      'm1',
      'fake-1-a1',
      'm3',
      'fake-1-a3',
    ]);
    expect(events.filter((event) => event.event.case === 'exited')).toHaveLength(1);
  });

  it('starts a new session when the rewind goes back before the first message', async ({
    expect,
  }) => {
    const { session, agent, events, running } = await conversation(['one']);
    await session.setModel('');

    await session.rewind(rewind('req-1', 'm1', RewindMode.CONVERSATION_AND_CODE));
    session.send(send('m2', 'afresh'));
    await waitFor(() => answers(events).length === 2);
    session.stop();
    await running;

    expect(agent.rewinds).toEqual(['m1']);
    expect(agent.starts[1]).not.toHaveProperty('resume');
    expect(agent.starts[1]).not.toHaveProperty('resumeSessionAt');
    expect(agent.starts[1]).not.toHaveProperty('model');
    expect(agent.transcripts.get('fake-2')?.map((message) => message.uuid)).toEqual([
      'm2',
      'fake-2-a1',
    ]);
  });

  it('interrupts the turn under way, and drops the messages held behind it', async ({ expect }) => {
    const { session, agent, events, running } = await conversation(['one']);
    session.send(send('m2', 'tool:Bash'));
    await waitFor(() => events.some((event) => event.event.case === 'permissionRequest'));
    session.send(send('m3', 'waiting'));

    const rewinding = session.rewind(rewind('req-1', 'm2', RewindMode.CONVERSATION));
    session.send(send('m4', 'after'));
    await rewinding;
    await waitFor(() => answers(events).includes('echo after'));
    session.stop();
    await running;

    expect(agent.interrupts).toBe(1);
    expect(agent.permissions).toEqual([{ behavior: 'deny', message: 'cancelled by the agent' }]);
    // The agent interrupted exits with an error once handed over: neither the rewind nor the
    // session fails for it.
    expect(reply(events, 'req-1')).toMatchObject({
      error: '',
      result: { case: 'rewound', value: { droppedMessageIds: ['m3'] } },
    });
    const exited = events
      .filter((event) => event.event.case === 'exited')
      .map((event) => event.event);
    expect(exited).toMatchObject([{ value: { reason: 'done', error: '' } }]);
    expect(agent.starts).toHaveLength(2);
    expect(answers(events)).not.toContain('echo waiting');
    expect(agent.received.map((message) => message.uuid)).toEqual(['m1', 'm2', 'm4']);
    expect(agent.transcripts.get('fake-1')?.map((message) => message.uuid)).toEqual([
      'm1',
      'fake-1-a1',
      'm4',
      'fake-1-a3',
    ]);
  });

  it('keeps the messages held when the conversation cannot be rewound', async ({ expect }) => {
    const { session, agent, events, running } = await conversation(['one'], {
      refuseResumeAt: true,
    });
    session.send(send('m2', 'tool:Bash'));
    await waitFor(() => events.some((event) => event.event.case === 'permissionRequest'));
    session.send(send('m3', 'waiting'));

    await session.rewind(rewind('req-1', 'm2', RewindMode.CONVERSATION));
    await waitFor(() => answers(events).includes('echo waiting'));
    session.stop();
    await running;

    expect(reply(events, 'req-1')?.error).toContain('the conversation goes on as it was');
    expect(agent.received.map((message) => message.uuid)).toContain('m3');
  });

  it('rewinds the conversation of an agent that cannot be interrupted', async ({ expect }) => {
    const { session, agent, events, running } = await conversation(['one'], {
      failControls: true,
    });
    session.send(send('m2', 'tool:Bash'));
    await waitFor(() => events.some((event) => event.event.case === 'permissionRequest'));

    const rewinding = session.rewind(rewind('req-1', 'm2', RewindMode.CONVERSATION));
    await waitFor(() => agent.interrupts === 1);
    const request = events.find((event) => event.event.case === 'permissionRequest')?.event;
    const requestId = request?.case === 'permissionRequest' ? request.value.requestId : '';
    session.decide(create(PermissionDecisionSchema, { requestId, allow: false }));
    await rewinding;
    session.stop();
    await running;

    expect(agent.starts).toHaveLength(2);
    expect(reply(events, 'req-1')?.error).toBe('');
  });

  it('is ready once the agent that takes over says init', async ({ expect }) => {
    const { session, agent, events, running } = await conversation(['one', 'two'], {
      init: { skills: [] },
    });

    await session.rewind(rewind('req-1', 'm2', RewindMode.CONVERSATION));
    session.stop();
    await running;

    expect(agent.starts).toHaveLength(2);
    expect(reply(events, 'req-1')?.error).toBe('');
  });

  it('starts no agent when the session stops before the rewind takes effect', async ({
    expect,
  }) => {
    const { session, agent, events, running } = await conversation(['one']);
    session.send(send('m2', 'tool:Bash'));
    await waitFor(() => events.some((event) => event.event.case === 'permissionRequest'));

    const rewinding = session.rewind(rewind('req-1', 'm2', RewindMode.CONVERSATION));
    session.stop();
    await rewinding;
    await running;

    expect(agent.starts).toHaveLength(1);
    expect(reply(events, 'req-1')?.error).toBe(
      'the conversation goes on as it was: the session stopped',
    );
    expect(events.filter((event) => event.event.case === 'exited')).toHaveLength(1);
  });

  it('gives the messages of the user one turn at a time', async ({ expect }) => {
    const { session, agent, events, running } = await conversation([]);
    session.send(send('m1', 'tool:Bash'));
    session.send(send('m2', 'two'));
    await waitFor(() => events.some((event) => event.event.case === 'permissionRequest'));

    expect(agent.received.map((message) => message.uuid)).toEqual(['m1']);
    await session.interrupt();
    await waitFor(() => answers(events).includes('echo two'));
    session.stop();
    await running;

    expect(agent.received.map((message) => message.uuid)).toEqual(['m1', 'm2']);
    expect(agent.transcripts.get('fake-1')?.map((message) => message.uuid)).toEqual([
      'm1',
      'fake-1-a1',
      'm2',
      'fake-1-a3',
    ]);
  });

  it('gives a message sent now before those waiting: the agent stops its turn for it', async ({
    expect,
  }) => {
    const { session, agent, events, running } = await conversation([]);
    session.send(send('m1', 'tool:Bash'));
    await waitFor(() => events.some((event) => event.event.case === 'permissionRequest'));
    session.send(send('m2', 'waiting'));

    session.send(create(SendSchema, { id: 'm3', text: 'now', now: true }));
    await waitFor(() => answers(events).includes('echo waiting'));
    session.stop();
    await running;

    expect(agent.interrupts).toBe(0);
    expect(agent.permissions).toEqual([{ behavior: 'deny', message: 'cancelled by the agent' }]);
    expect(agent.received.map((message) => message.uuid)).toEqual(['m1', 'm3', 'm2']);
    expect(agent.received.map((message) => message.priority)).toEqual([
      undefined,
      'now',
      undefined,
    ]);
  });

  it('gives the messages sent now in the order they came', async ({ expect }) => {
    const { session, agent, events, running } = await conversation([]);
    session.send(send('m1', 'tool:Bash'));
    await waitFor(() => events.some((event) => event.event.case === 'permissionRequest'));
    session.send(send('m2', 'waiting'));

    session.send(create(SendSchema, { id: 'm3', text: 'first now', now: true }));
    session.send(create(SendSchema, { id: 'm4', text: 'second now', now: true }));
    await waitFor(() => answers(events).includes('echo waiting'));
    session.stop();
    await running;

    expect(agent.received.map((message) => message.uuid)).toEqual(['m1', 'm3', 'm4', 'm2']);
  });

  it('gives a message sent during a turn at once, which the agent takes in between two steps', async ({
    expect,
  }) => {
    const { session, agent, events, running } = await conversation([]);
    session.send(send('m1', 'steps:2'));
    await waitFor(() => agent.received.length === 1);

    session.send(send('m2', 'stop everything'));
    await waitFor(() => agent.queued().includes('m2'));
    agent.step();
    await waitFor(() => agent.folded.length === 1);
    agent.step();
    await waitFor(() => answers(events).includes('echo steps:2'));
    session.stop();
    await running;

    expect(agent.folded).toEqual(['m2']);
    expect(agent.received.map((message) => message.uuid)).toEqual(['m1', 'm2']);
    // The message taken during the turn is an entry of its own, which a rewind or a fork can name.
    expect(agent.transcripts.get('fake-1')?.map((message) => message.uuid)).toEqual([
      'm1',
      'fake-1-a1',
      'm2',
      'fake-1-a3',
      'fake-1-a4',
    ]);
    expect(events.filter((event) => event.event.case === 'exited')).toMatchObject([
      { event: { value: { reason: 'done' } } },
    ]);
  });

  it('ends the turn once the agent has taken every message given during it', async ({ expect }) => {
    const { session, agent, events, running } = await conversation([]);
    session.send(send('m1', 'tool:Bash'));
    await waitFor(() => events.some((event) => event.event.case === 'permissionRequest'));
    session.send(send('m2', 'after'));
    await waitFor(() => agent.queued().includes('m2'));

    // The stop refuses the permission, which ends the turn; the message waiting for a turn of its
    // own still comes before the session ends.
    session.stop();
    await running;

    expect(agent.folded).toEqual([]);
    expect(answers(events)).toEqual(['echo tool:Bash', 'echo after']);
  });

  it('follows the turns of an agent that tells neither what it takes nor what a turn took', async ({
    expect,
  }) => {
    const { session, agent, events, running } = await conversation([], { untold: true });
    session.send(send('m1', 'tool:Bash'));
    await waitFor(() => events.some((event) => event.event.case === 'permissionRequest'));
    session.send(send('m2', 'after'));
    await waitFor(() => agent.queued().includes('m2'));

    session.stop();
    await running;

    expect(answers(events)).toEqual(['echo tool:Bash', 'echo after']);
  });

  it('takes back a message that waits in the queue of the agent, not one it took', async ({
    expect,
  }) => {
    const { session, agent, events, running } = await conversation([]);
    session.send(send('m1', 'steps:1'));
    await waitFor(() => agent.received.length === 1);
    session.send(send('m2', 'never mind'));
    await waitFor(() => agent.queued().includes('m2'));

    await session.withdraw(withdraw('req-1', 'm2'));
    await session.withdraw(withdraw('req-2', 'm1'));
    await session.withdraw(withdraw('req-3', 'unknown'));
    await session.withdraw(withdraw('req-4', ''));
    agent.step();
    await waitFor(() => answers(events).includes('echo steps:1'));
    session.stop();
    await running;

    expect(
      ['req-1', 'req-2', 'req-3', 'req-4'].map((id) => {
        const result = reply(events, id)?.result;
        return result?.case === 'withdrawn' && result.value.withdrawn;
      }),
    ).toEqual([true, false, false, false]);
    expect(agent.withdrawn).toEqual(['m2']);
    expect(agent.received.map((message) => message.uuid)).toEqual(['m1']);
  });

  it('takes back a message the agent cancels once the withdrawal answered it was too late', async ({
    expect,
  }) => {
    const { session, agent, events, running } = await conversation([], { cancelsLate: true });
    session.send(send('m1', 'steps:1'));
    await waitFor(() => agent.received.length === 1);
    session.send(send('m2', 'never mind'));
    await waitFor(() => agent.queued().includes('m2'));

    const withdrawing = session.withdraw(withdraw('req-1', 'm2'));
    agent.step();
    await withdrawing;
    await waitFor(() => answers(events).includes('echo steps:1'));
    session.stop();
    await running;

    expect(reply(events, 'req-1')?.result).toMatchObject({ value: { withdrawn: true } });
    expect(agent.folded).toEqual([]);
    expect(events.some((event) => event.event.case === 'messageDropped')).toBe(false);
  });

  it('says a message the agent cancels after the withdrawal gave up on it was withdrawn', async ({
    expect,
  }) => {
    const { session, agent, events, running } = await conversation(
      [],
      { cancelsLate: true },
      { withdrawTimeout: 1 },
    );
    session.send(send('m1', 'steps:1'));
    await waitFor(() => agent.received.length === 1);
    session.send(send('m2', 'never mind'));
    await waitFor(() => agent.queued().includes('m2'));

    await session.withdraw(withdraw('req-1', 'm2'));
    agent.step();
    await waitFor(() => answers(events).includes('echo steps:1'));
    session.stop();
    await running;

    expect(reply(events, 'req-1')?.result).toMatchObject({ value: { withdrawn: false } });
    expect(
      events.flatMap((event) => (event.event.case === 'messageDropped' ? [event.event.value] : [])),
    ).toMatchObject([{ messageId: 'm2', withdrawn: true }]);
  });

  it('says a message the agent lets go on its own was dropped', async ({ expect }) => {
    const { session, agent, events, running } = await conversation([], { discards: 'lost' });
    session.send(send('m1', 'steps:1'));
    await waitFor(() => agent.received.length === 1);
    session.send(send('m2', 'lost'));
    await waitFor(() => agent.queued().includes('m2'));

    agent.step();
    await waitFor(() => answers(events).includes('echo steps:1'));
    session.stop();
    await running;

    expect(
      events.flatMap((event) => (event.event.case === 'messageDropped' ? [event.event.value] : [])),
    ).toMatchObject([{ messageId: 'm2', withdrawn: false }]);
    expect(agent.received.map((message) => message.uuid)).toEqual(['m1']);
  });

  it('ends the turn a message opened once the agent lets it go before it starts', async ({
    expect,
  }) => {
    const { session, agent, events, running } = await conversation([], { discards: 'lost' });
    session.send(send('m1', 'lost'));
    await waitFor(() => events.some((event) => event.event.case === 'messageDropped'));

    session.send(send('m2', 'kept'));
    await waitFor(() => answers(events).includes('echo kept'));
    session.stop();
    await running;

    expect(
      events.flatMap((event) => (event.event.case === 'messageDropped' ? [event.event.value] : [])),
    ).toMatchObject([{ messageId: 'm1', withdrawn: false }]);
    expect(agent.received.map((message) => message.uuid)).toEqual(['m2']);
  });

  it('stops at once after the message that opened the turn was let go', async ({ expect }) => {
    const { session, agent, events, running } = await conversation([], { discards: 'lost' });
    session.send(send('m1', 'lost'));
    await waitFor(() => events.some((event) => event.event.case === 'messageDropped'));

    session.stop();
    await running;

    expect(agent.received).toEqual([]);
  });

  it('takes back a message held while the agent cannot take it yet', async ({ expect }) => {
    const { session, agent, events } = setup({ settings: 'stalls' }, { followTimeout: 50 });
    const running = session.run(create(StartSchema, { cwd: '/work', resume: 'fake-0' }));
    // The agent resuming its conversation is set to the model of the settings first.
    session.send(send('m1', 'held'));
    session.send(send('m2', 'kept'));

    await session.withdraw(withdraw('req-1', 'm1'));
    await waitFor(() => answers(events).includes('echo kept'));
    session.stop();
    await running;

    expect(reply(events, 'req-1')?.result).toMatchObject({ value: { withdrawn: true } });
    expect(agent.received.map((message) => message.uuid)).toEqual(['m2']);
  });

  it('withdraws nothing from an agent that cannot take a message back', async ({ expect }) => {
    for (const behaviour of [{ failControls: true }, { keepsItsQueue: true }]) {
      const { session, agent, events, running } = await conversation([], behaviour);
      session.send(send('m1', 'steps:1'));
      await waitFor(() => agent.received.length === 1);
      session.send(send('m2', 'kept'));
      await waitFor(() => agent.queued().includes('m2'));

      await session.withdraw(withdraw('req-1', 'm2'));
      agent.step();
      await waitFor(() => answers(events).includes('echo steps:1'));
      session.stop();
      await running;

      expect(reply(events, 'req-1')?.result).toMatchObject({ value: { withdrawn: false } });
      expect(agent.folded).toEqual(['m2']);
    }
  });

  it('gives the messages waiting in the queue of the agent again after a rewind of the files', async ({
    expect,
  }) => {
    const { session, agent, events, running } = await conversation(['one']);
    session.send(send('m2', 'tool:Bash'));
    await waitFor(() => events.some((event) => event.event.case === 'permissionRequest'));
    session.send(send('m3', 'waiting'));
    await waitFor(() => agent.queued().includes('m3'));

    await session.rewind(rewind('req-1', 'm2', RewindMode.CODE));
    await waitFor(() => answers(events).includes('echo waiting'));
    session.stop();
    await running;

    expect(reply(events, 'req-1')).toMatchObject({ error: '', result: { case: 'rewound' } });
    expect(agent.rewinds).toEqual(['m2']);
    // Taken out of the queue so that the turn ends before the files go back, then given again.
    expect(agent.withdrawn).toEqual(['m3']);
    expect(agent.received.map((message) => message.uuid)).toEqual(['m1', 'm2', 'm3']);
  });

  it('says which files it rewound when the conversation cannot be', async ({ expect }) => {
    const { session, events, running } = await conversation(['one', 'two'], {
      refuseResumeAt: true,
    });

    await session.rewind(rewind('req-1', 'm2', RewindMode.CONVERSATION_AND_CODE));
    session.stop();
    await running;

    expect(reply(events, 'req-1')).toMatchObject({
      error: 'the conversation goes on as it was: resume refused',
      result: { case: 'rewound', value: { filesChanged: ['src/a.ts'], insertions: 3 } },
    });
  });

  it('gives a message sent right after a rewind to the agent that takes over', async ({
    expect,
  }) => {
    const { session, agent, events, running } = await conversation(['one', 'two']);

    const rewinding = session.rewind(rewind('req-1', 'm2', RewindMode.CONVERSATION));
    session.send(send('m3', 'after'));
    await rewinding;
    await waitFor(() => answers(events).includes('echo after'));
    session.stop();
    await running;

    expect(agent.starts).toHaveLength(2);
    expect(agent.transcripts.get('fake-1')?.map((message) => message.uuid)).toEqual([
      'm1',
      'fake-1-a1',
      'm3',
      'fake-1-a3',
    ]);
  });

  it('interrupts the turn under way before it rewinds the files', async ({ expect }) => {
    const { session, agent, events, running } = await conversation(['one'], {
      rewind: { canRewind: true, filesChanged: ['src/b.ts'] },
      applied: { canRewind: true, skippedLinks: 2 },
    });
    session.send(send('m2', 'tool:Bash'));
    await waitFor(() => events.some((event) => event.event.case === 'permissionRequest'));

    await session.rewind(rewind('req-1', 'm2', RewindMode.CODE));
    session.stop();
    await running;

    expect(agent.interrupts).toBe(1);
    expect(agent.rewinds).toEqual(['m2']);
    const cancelled = events.findIndex((event) => event.event.case === 'permissionCancelled');
    const replied = events.findIndex((event) => event.event.case === 'reply');
    expect(cancelled).toBeLessThan(replied);
    expect(reply(events, 'req-1')?.result.value).toMatchObject({
      filesChanged: ['src/b.ts'],
      insertions: 0,
      deletions: 0,
      skippedLinks: 2,
    });
  });

  it('refuses a rewind while another is under way', async ({ expect }) => {
    const { session, events, running } = await conversation(['one', 'two']);

    const first = session.rewind(rewind('req-1', 'm2', RewindMode.CONVERSATION));
    await session.rewind(rewind('req-2', 'm1', RewindMode.CODE));
    await first;
    session.stop();
    await running;

    expect(reply(events, 'req-1')?.error).toBe('');
    expect(reply(events, 'req-2')?.error).toBe('a rewind is under way');
  });

  it('names no session for the agent that takes over a session the service named', async ({
    expect,
  }) => {
    const { session, agent, events, running } = await conversation(['one', 'two'], {}, {}, 'ses-1');

    await session.rewind(rewind('req-1', 'm2', RewindMode.CONVERSATION));
    await session.rewind(rewind('req-2', 'm1', RewindMode.CONVERSATION));
    session.send(send('m3', 'afresh'));
    await waitFor(() => answers(events).includes('echo afresh'));
    session.stop();
    await running;

    expect(replies(events).map((answer) => answer.error)).toEqual(['', '']);
    expect(agent.starts[0]).toMatchObject({ sessionId: 'ses-1' });
    expect(agent.starts[1]).toMatchObject({ resume: 'ses-1', resumeSessionAt: 'ses-1-a1' });
    expect(agent.starts[1]).not.toHaveProperty('sessionId');
    expect(agent.starts[2]).not.toHaveProperty('sessionId');
    expect(agent.starts[2]).not.toHaveProperty('resume');
    expect(events.filter((event) => event.event.case === 'exited')).toMatchObject([
      { event: { value: { reason: 'done' } } },
    ]);
  });

  it('resumes the session as it was when the agent cannot take over', async ({ expect }) => {
    const { session, agent, events, running } = await conversation(['one', 'two'], {
      refuseResumeAt: true,
    });

    await session.rewind(rewind('req-1', 'm2', RewindMode.CONVERSATION));
    session.send(send('m3', 'still here'));
    await waitFor(() => answers(events).includes('echo still here'));
    session.stop();
    await running;

    expect(reply(events, 'req-1')?.error).toBe(
      'the conversation goes on as it was: resume refused',
    );
    expect(agent.starts).toHaveLength(3);
    expect(agent.starts[2]).toMatchObject({ resume: 'fake-1' });
    expect(agent.starts[2]).not.toHaveProperty('resumeSessionAt');
    expect(agent.transcripts.get('fake-1')?.map((message) => message.uuid)).toEqual([
      'm1',
      'fake-1-a1',
      'm2',
      'fake-1-a3',
      'm3',
      'fake-1-a5',
    ]);
    expect(events.filter((event) => event.event.case === 'exited')).toHaveLength(1);
  });

  it('changes nothing when the rewind names no message or no mode', async ({ expect }) => {
    const { session, agent, events, running } = await conversation(['one']);

    await session.rewind(rewind('req-1', 'unknown', RewindMode.CONVERSATION_AND_CODE));
    await session.rewind(rewind('req-2', 'fake-1-a1', RewindMode.CONVERSATION));
    await session.rewind(rewind('req-3', 'm1', RewindMode.UNSPECIFIED));
    session.stop();
    await running;

    expect(replies(events).map((answer) => answer.error)).toEqual([
      'no message unknown of the user in the session',
      'no message fake-1-a1 of the user in the session',
      'no rewind mode',
    ]);
    expect(agent.rewinds).toEqual([]);
    expect(agent.starts).toHaveLength(1);
  });

  it('finds the messages a fork copied by the identifiers they were sent with', async ({
    expect,
  }) => {
    const { sdk, agent } = fakeQuery();
    const resumed = (sessionId: string) => {
      const events: Event[] = [];
      const session = new AgentSession(sdk, (event) => events.push(event), { HOME: '/home' });
      const running = session.run(
        create(StartSchema, { cwd: '/work', resume: sessionId, env: { CLAUDE_CONFIG_DIR: '/cc' } }),
      );
      return { session, events, running };
    };
    const source = new AgentSession(sdk, () => {}, {});
    for (const [index, text] of ['one', 'two', 'three'].entries()) {
      source.send(send(`m${String(index + 1)}`, text));
    }
    const sourceRunning = source.run(create(StartSchema, { cwd: '/work' }));
    await waitFor(() => (agent.transcripts.get('fake-1')?.length ?? 0) === 6);
    await source.fork(create(ForkSchema, { requestId: 'req-1', messageId: 'm3' }));
    source.stop();
    await sourceRunning;

    // The fork holds m1 and m2 under new identifiers: fork-of-fake-1-c0 and fork-of-fake-1-c2.
    const fork = resumed('fork-of-fake-1');
    await fork.session.rewind(rewind('req-2', 'm2', RewindMode.CODE));
    await fork.session.fork(create(ForkSchema, { requestId: 'req-3', messageId: 'm2' }));
    await fork.session.rewind(rewind('req-4', 'm3', RewindMode.CODE));
    await fork.session.rewind(rewind('req-6', 'm2', RewindMode.CONVERSATION));
    fork.session.stop();
    await fork.running;

    expect(reply(fork.events, 'req-6')?.error).toBe('');
    expect(agent.starts.at(-1)).toMatchObject({
      resume: 'fork-of-fake-1',
      resumeSessionAt: 'fork-of-fake-1-c1',
    });

    expect(agent.rewinds).toEqual(['fork-of-fake-1-c2']);
    expect(agent.forks.at(-1)).toEqual({
      sessionId: 'fork-of-fake-1',
      upToMessageId: 'fork-of-fake-1-c1',
      dir: '/work',
    });
    expect(replies(fork.events)).toMatchObject([
      { requestId: 'req-2', error: '' },
      {
        requestId: 'req-3',
        result: { case: 'forked', value: { sessionId: 'fork-of-fork-of-fake-1' } },
      },
      { requestId: 'req-4', error: 'no message m3 of the user in the session' },
      { requestId: 'req-6', error: '' },
    ]);

    // The fork of the fork links its copies to those of the fork, which link to the originals.
    const second = resumed('fork-of-fork-of-fake-1');
    await second.session.rewind(rewind('req-5', 'm1', RewindMode.CODE));
    second.session.stop();
    await second.running;

    expect(reply(second.events, 'req-5')?.error).toBe('');
    expect(agent.rewinds).toEqual(['fork-of-fake-1-c2', 'fork-of-fork-of-fake-1-c0']);
    expect(new Set(agent.configDirectories)).toEqual(new Set(['/cc']));
  });

  it('reads the fork links from the configuration of Claude Code in the home folder', async ({
    expect,
  }) => {
    const { sdk, agent } = fakeQuery();
    const session = new AgentSession(sdk, () => {}, { HOME: '/home/me' });
    const running = session.run(create(StartSchema, { cwd: '/work' }));
    session.send(send('m1', 'one'));
    await waitFor(() => (agent.transcripts.get('fake-1')?.length ?? 0) === 2);

    await session.fork(create(ForkSchema, { requestId: 'req-1', messageId: 'm9' }));
    session.stop();
    await running;

    expect(agent.configDirectories).toEqual(['/home/me/.claude']);
  });

  it('forks before the first copy of a message given again', async ({ expect }) => {
    // The agent killed wrote m2 and never answered it; given again as k2, it holds both copies.
    // m3 was let go before it was written, and given again as k3.
    const { session, agent, events, running } = await conversation(['one', 'two']);
    session.send(send('k2', 'two'));
    session.send(send('k3', 'three'));
    await waitFor(() => answers(events).length === 4);

    await session.fork(
      create(ForkSchema, { requestId: 'req-1', messageId: 'm2', againMessageId: 'k2' }),
    );
    await session.fork(
      create(ForkSchema, { requestId: 'req-2', messageId: 'm3', againMessageId: 'k3' }),
    );
    session.stop();
    await running;

    expect(agent.forks).toEqual([
      { sessionId: 'fake-1', upToMessageId: 'fake-1-a1', dir: '/work' },
      { sessionId: 'fake-1', upToMessageId: 'fake-1-a5', dir: '/work' },
    ]);
    expect(replies(events).map((answer) => answer.error)).toEqual(['', '']);
  });

  it('forks the conversation before the message into a new session', async ({ expect }) => {
    const { session, agent, events, running } = await conversation(['one', 'two']);

    await session.fork(create(ForkSchema, { requestId: 'req-1', messageId: 'm2' }));
    await session.fork(create(ForkSchema, { requestId: 'req-2', messageId: 'm1' }));
    await session.fork(create(ForkSchema, { requestId: 'req-3', messageId: 'm9' }));
    session.stop();
    await running;

    expect(agent.forks).toEqual([
      { sessionId: 'fake-1', upToMessageId: 'fake-1-a1', dir: '/work' },
    ]);
    expect(replies(events)).toMatchObject([
      {
        requestId: 'req-1',
        error: '',
        result: { case: 'forked', value: { sessionId: 'fork-of-fake-1' } },
      },
      { requestId: 'req-2', error: '', result: { case: 'forked', value: { sessionId: '' } } },
      { requestId: 'req-3', error: 'no message m9 of the user in the session' },
    ]);
    expect(agent.starts).toHaveLength(1);
  });
});

/** The turns the agent ended, each as the messages it took and whether it was interrupted. */
const turns = (events: Event[]): { took: string[]; interrupted: boolean }[] =>
  events.flatMap((event) => {
    if (event.event.case !== 'agentMessage') {
      return [];
    }
    const message = JSON.parse(event.event.value.json) as {
      type: string;
      subtype?: string;
      user_message_uuids?: string[];
    };
    return message.type === 'result'
      ? [
          {
            took: message.user_message_uuids ?? [],
            interrupted: message.subtype === 'error_during_execution',
          },
        ]
      : [];
  });

/**
 * An agent that answers a message it took in between two steps only once the test says so, and
 * puts it back in its queue when a stop crosses it.
 */
const requeues: FakeBehaviour = {
  thinksAfterFolding: true,
  capabilities: ['interrupt_requeue_taken_v1'],
};

/** The messages the agent relayed of the type and the subtype given, as Claude Code writes them. */
const relayed = (events: Event[], type: string, subtype?: string): Record<string, unknown>[] =>
  events.flatMap((event) => {
    if (event.event.case !== 'agentMessage') {
      return [];
    }
    const message = JSON.parse(event.event.value.json) as Record<string, unknown>;
    return message['type'] === type && message['subtype'] === subtype ? [message] : [];
  });

/** The calls of tools the agent relayed, by the identifier of their tool_use. */
const called = (events: Event[]): string[] =>
  relayed(events, 'assistant').flatMap((message) => {
    const { content } = message['message'] as { content: { type: string; id?: string }[] };
    return content.flatMap((block) => (block.type === 'tool_use' ? [block.id ?? ''] : []));
  });

/** The calls whose task the agent said it runs, by the identifier of their tool_use. */
const tasks = (events: Event[]): string[] =>
  relayed(events, 'system', 'task_started').map((message) => String(message['tool_use_id']));

/** The messages of the user the agent said, as relayed, were in the state given. */
const told = (events: Event[], state: string): string[] =>
  events.flatMap((event) => {
    if (event.event.case !== 'agentMessage') {
      return [];
    }
    const message = JSON.parse(event.event.value.json) as {
      type: string;
      command_uuid?: string;
      state?: string;
    };
    return message.type === 'command_lifecycle' && message.state === state
      ? [message.command_uuid ?? '']
      : [];
  });

describe.concurrent('a stop with messages waiting in the queue', () => {
  it('stops the turn under way, and the messages waiting come next in their order', async ({
    expect,
  }) => {
    const { session, agent, events, running } = await conversation([], { worksOn: 'long' });
    session.send(send('m1', 'long'));
    await waitFor(() => agent.received.length === 1);
    session.send(send('m2', 'two'));
    session.send(send('m3', 'three'));
    await waitFor(() => agent.queued().length === 2);

    await session.interrupt(['m2', 'm3']);
    await waitFor(() => answers(events).includes('echo three'));
    session.stop();
    await running;

    expect(agent.received.map((message) => message.uuid)).toEqual(['m1', 'm2', 'm3']);
    expect(turns(events)).toEqual([
      { took: ['m1'], interrupted: true },
      { took: ['m2'], interrupted: false },
      { took: ['m3'], interrupted: false },
    ]);
  });

  it('stops the turn of a message the agent had not read yet as the stop came', async ({
    expect,
  }) => {
    const { session, agent, events } = setup({ worksOn: 'long', readsLate: true });
    const running = session.run(create(StartSchema, { cwd: '/work' }));
    session.send(send('m1', 'long'));
    session.send(send('m2', 'two'));

    await session.interrupt(['m2']);
    await waitFor(() => answers(events).includes('echo two'));
    session.stop();
    await running;

    expect(agent.received.map((message) => message.uuid)).toEqual(['m1', 'm2']);
    expect(turns(events)).toEqual([
      { took: ['m1'], interrupted: true },
      { took: ['m2'], interrupted: false },
    ]);
  });

  it('stops the turn of a message held while the agent took the model of the settings', async ({
    expect,
  }) => {
    const { session, agent, events } = setup(
      { worksOn: 'long', settings: { applied: {}, effective: { model: 'opus' } } },
      { followTimeout: 50 },
    );
    const running = session.run(create(StartSchema, { cwd: '/work', resume: 'fake-0' }));
    session.send(send('m1', 'long'));
    session.send(send('m2', 'two'));

    await session.interrupt(['m2']);
    await waitFor(() => answers(events).includes('echo two'));
    session.stop();
    await running;

    expect(agent.models, 'the messages waited for the model of the settings').toEqual(['opus']);
    expect(turns(events)).toEqual([
      { took: ['m1'], interrupted: true },
      { took: ['m2'], interrupted: false },
    ]);
  });

  it('stops the turn the user saw that took in a message waiting, which the agent puts back', async ({
    expect,
  }) => {
    const { session, agent, events, running } = await conversation([], requeues);
    session.send(send('m1', 'steps:2'));
    await waitFor(() => agent.received.length === 1);
    session.send(send('m2', 'folded'));
    await waitFor(() => agent.queued().includes('m2'));
    agent.step();
    await waitFor(() => agent.folded.includes('m2'));

    await session.interrupt(['m2']);
    await waitFor(() => answers(events).includes('echo folded'));
    session.stop();
    await running;

    expect(agent.stops).toEqual([{ named: ['m1', 'm2'], turn: 'stopped' }]);
    expect(agent.putBack).toEqual(['m2']);
    expect(turns(events)).toEqual([
      { took: ['m1'], interrupted: true },
      { took: ['m2'], interrupted: false },
    ]);
  });

  it('stops the turn of a message taken in, the others waiting coming after it', async ({
    expect,
  }) => {
    const { session, agent, events, running } = await conversation([], requeues);
    session.send(send('m1', 'steps:2'));
    await waitFor(() => agent.received.length === 1);
    session.send(send('m2', 'folded'));
    await waitFor(() => agent.queued().includes('m2'));
    agent.step();
    await waitFor(() => agent.folded.includes('m2'));
    session.send(send('m3', 'waiting'));
    await waitFor(() => agent.queued().includes('m3'));

    // The app saw both waiting, the agent having taken m2 in meanwhile.
    await session.interrupt(['m2', 'm3']);
    await waitFor(() => answers(events).includes('echo waiting'));
    session.stop();
    await running;

    expect(agent.stops).toEqual([{ named: ['m1', 'm2'], turn: 'stopped' }]);
    expect(turns(events)).toEqual([
      { took: ['m1'], interrupted: true },
      { took: ['m2'], interrupted: false },
      { took: ['m3'], interrupted: false },
    ]);
  });

  it('keeps a message the agent takes in as the stop is on its way', async ({ expect }) => {
    const { session, agent, events, running } = await conversation([], {
      ...requeues,
      tellsLate: 30,
    });
    session.send(send('m1', 'steps:2'));
    await waitFor(() => turns(events).length === 0 && agent.received.length === 1);
    session.send(send('m2', 'folded'));
    await waitFor(() => agent.queued().includes('m2'));

    agent.step();
    await waitFor(() => agent.folded.includes('m2'));
    expect(told(events, 'started'), 'the runner has not heard the agent took m2 in').not.toContain(
      'm2',
    );
    await session.interrupt(['m2']);
    await waitFor(() => answers(events).includes('echo folded'));
    session.stop();
    await running;

    expect(agent.putBack).toEqual(['m2']);
    expect(turns(events)).toEqual([
      { took: ['m1'], interrupted: true },
      { took: ['m2'], interrupted: false },
    ]);
  });

  it('spares the turn a message waiting opens as the stop is on its way', async ({ expect }) => {
    const { session, agent, events, running } = await conversation([], { tellsLate: 30 });
    session.send(send('m1', 'one'));
    session.send(send('m2', 'steps:1'));
    await waitFor(() => agent.received.length === 2);

    expect(told(events, 'started'), 'the runner has not heard m2 opened a turn').not.toContain(
      'm2',
    );
    await session.interrupt(['m2']);
    agent.step();
    await waitFor(() => answers(events).includes('echo steps:1'));
    session.stop();
    await running;

    expect(agent.stops).toEqual([{ named: ['m1'], turn: 'spared' }]);
    expect(turns(events)).toEqual([
      { took: ['m1'], interrupted: false },
      { took: ['m2'], interrupted: false },
    ]);
  });

  it('holds the messages sent after a stop until it went', async ({ expect }) => {
    const { session, agent, events } = setup(
      { worksOn: 'long', settings: { applied: {}, effective: { model: 'opus' } } },
      { followTimeout: 50 },
    );
    const running = session.run(create(StartSchema, { cwd: '/work', resume: 'fake-0' }));
    session.send(send('m1', 'long'));
    const stopping = session.interrupt([]);
    session.send(send('m2', 'two'));
    session.send(send('m3', 'withdrawn'));
    await session.withdraw(withdraw('req-1', 'm3'));

    await stopping;
    await waitFor(() => answers(events).includes('echo two'));
    session.stop();
    await running;

    expect(reply(events, 'req-1')?.result).toMatchObject({ value: { withdrawn: true } });
    expect(agent.received.map((message) => message.uuid)).toEqual(['m1', 'm2']);
    expect(turns(events)).toEqual([
      { took: ['m1'], interrupted: true },
      { took: ['m2'], interrupted: false },
    ]);
  });

  it('lets the turn of a message that waited as the user stopped go on', async ({ expect }) => {
    const { session, agent, events, running } = await conversation([], { worksOn: 'two' });
    session.send(send('m1', 'one'));
    session.send(send('m2', 'two'));
    await waitFor(() => agent.received.length === 2);

    // The stop was meant for the turn of m1, over by the time it came.
    await session.interrupt(['m2']);
    expect(agent.interrupts).toBe(0);
    await session.interrupt([]);
    await waitFor(() => turns(events).length === 2);
    session.stop();
    await running;

    expect(agent.interrupts).toBe(1);
    expect(turns(events)).toEqual([
      { took: ['m1'], interrupted: false },
      { took: ['m2'], interrupted: true },
    ]);
  });
});

describe.concurrent('a send now', () => {
  const sendsNow: FakeBehaviour = { worksOn: 'long', capabilities: ['interrupt_send_now_v1'] };

  it('has the turn make way for the message, the messages waiting going in their order', async ({
    expect,
  }) => {
    const { session, agent, events, running } = await conversation([], sendsNow);
    session.send(send('m1', 'long'));
    await waitFor(() => agent.received.length === 1);
    session.send(send('m2', 'two'));
    session.send(send('m3', 'three'));
    await waitFor(() => agent.queued().length === 2);

    await session.sendNow('m3');
    await waitFor(() => answers(events).includes('echo three'));
    session.stop();
    await running;

    expect(agent.sentNow).toEqual(['m3']);
    expect(agent.interrupts, 'a send now is no stop').toBe(0);
    expect(agent.received.map((message) => message.uuid)).toEqual(['m1', 'm2', 'm3']);
    expect(turns(events)).toEqual([
      { took: ['m1'], interrupted: true },
      { took: ['m2'], interrupted: false },
      { took: ['m3'], interrupted: false },
    ]);
  });

  it('changes nothing once the agent took the message in', async ({ expect }) => {
    const { session, agent, events, running } = await conversation([], sendsNow);
    session.send(send('m1', 'steps:2'));
    await waitFor(() => agent.received.length === 1);
    session.send(send('m2', 'folded'));
    await waitFor(() => agent.queued().includes('m2'));
    agent.step();
    await waitFor(() => agent.folded.includes('m2'));

    await session.sendNow('m2');
    await session.sendNow('unknown');
    agent.step();
    await waitFor(() => answers(events).includes('echo steps:2'));
    session.stop();
    await running;

    expect(agent.sentNow).toEqual([]);
    expect(agent.interrupts).toBe(0);
    expect(turns(events)).toEqual([{ took: ['m1', 'm2'], interrupted: false }]);
  });

  it('waits for the agent to queue the message before it asks', async ({ expect }) => {
    const { session, agent, events, running } = await conversation([], { ...sendsNow, admits: 20 });
    session.send(send('m1', 'long'));
    await waitFor(() => agent.received.length === 1);
    session.send(send('m2', 'two'));

    await session.sendNow('m2');
    await waitFor(() => answers(events).includes('echo two'));
    session.stop();
    await running;

    expect(agent.sentNow).toEqual(['m2']);
    expect(turns(events)).toEqual([
      { took: ['m1'], interrupted: true },
      { took: ['m2'], interrupted: false },
    ]);
  });

  it('reaches the turn of a message the agent had not read yet', async ({ expect }) => {
    const { session, agent, events } = setup({ ...sendsNow, readsLate: true });
    const running = session.run(create(StartSchema, { cwd: '/work' }));
    session.send(send('m1', 'long'));
    session.send(send('m2', 'two'));

    await session.sendNow('m2');
    await waitFor(() => answers(events).includes('echo two'));
    session.stop();
    await running;

    expect(agent.sentNow).toEqual(['m2']);
    expect(turns(events)).toEqual([
      { took: ['m1'], interrupted: true },
      { took: ['m2'], interrupted: false },
    ]);
  });

  it('stops the turn of an agent that cannot make way, while the message waits', async ({
    expect,
  }) => {
    const { session, agent, events, running } = await conversation([], { worksOn: 'long' });
    session.send(send('m1', 'long'));
    await waitFor(() => agent.received.length === 1);
    session.send(send('m2', 'two'));
    await waitFor(() => agent.queued().includes('m2'));

    await session.sendNow('m2');
    await waitFor(() => answers(events).includes('echo two'));
    await session.sendNow('m2');
    session.stop();
    await running;

    expect(agent.sentNow).toEqual([]);
    expect(agent.interrupts).toBe(1);
    expect(turns(events)).toEqual([
      { took: ['m1'], interrupted: true },
      { took: ['m2'], interrupted: false },
    ]);
  });

  it('stops the turn when the agent found no message to send now, though one waits', async ({
    expect,
  }) => {
    const { session, agent, events, logs, running } = await conversation(
      [],
      {
        ...requeues,
        capabilities: ['interrupt_send_now_v1', 'interrupt_requeue_taken_v1'],
        tellsLate: 30,
      },
      // The send now asks at once, while the runner has not heard the step it waits on is over.
      { taskTimeout: 0 },
    );
    session.send(send('m1', 'steps:2'));
    // The runner has heard what the agent can do, and that it took m1.
    await waitFor(() => told(events, 'started').includes('m1'));
    session.send(send('m2', 'folded'));
    await waitFor(() => agent.queued().includes('m2'));
    agent.step();
    await waitFor(() => agent.folded.includes('m2'));

    expect(told(events, 'started'), 'the runner has not heard the agent took m2 in').not.toContain(
      'm2',
    );
    await session.sendNow('m2');
    await waitFor(() => answers(events).includes('echo folded'));
    session.stop();
    await running;

    expect(agent.sentNow).toEqual(['m2']);
    expect(agent.stops).toEqual([{ named: ['m1'], turn: 'stopped' }]);
    expect(agent.putBack).toEqual(['m2']);
    expect(logs).toContain(
      'the agent found no message to send now: the turn under way is stopped instead',
    );
  });

  it('stops the turn when the SDK offers no way to ask for a send now, and says so', async ({
    expect,
  }) => {
    const { session, agent, events, logs, running } = await conversation([], {
      ...sendsNow,
      noRequest: true,
    });
    session.send(send('m1', 'long'));
    await waitFor(() => agent.received.length === 1);
    session.send(send('m2', 'two'));
    await waitFor(() => agent.queued().includes('m2'));

    await session.sendNow('m2');
    await waitFor(() => answers(events).includes('echo two'));
    session.stop();
    await running;

    expect(agent.stops).toEqual([{ named: undefined, turn: 'stopped' }]);
    expect(logs).toEqual([
      'the SDK offers no way to ask for a send now: the turn under way is stopped instead',
      'the SDK offers no way to name the turn a stop is for: it stops whatever runs',
    ]);
  });

  it('moves the command the turn waits on to the background, the turn taking the message', async ({
    expect,
  }) => {
    const { session, agent, events, logs, running } = await conversation([], {
      ...sendsNow,
      runsTasks: 0,
    });
    session.send(send('m1', 'steps:2'));
    await waitFor(() => agent.received.length === 1);
    session.send(send('m2', 'two'));
    await waitFor(() => agent.queued().includes('m2') && tasks(events).includes('toolu_1'));

    await session.sendNow('m2');
    await waitFor(() => agent.folded.includes('m2'));
    agent.step();
    await waitFor(() => turns(events).length === 1);
    session.stop();
    await running;

    expect(agent.backgrounded).toEqual(['toolu_1']);
    expect(agent.sentNow, 'nothing stops the turn').toEqual([]);
    expect(agent.interrupts).toBe(0);
    expect(turns(events)).toEqual([{ took: ['m1', 'm2'], interrupted: false }]);
    expect(logs).toEqual(['a send now moved 1 task(s) to the background']);
  });

  it('waits for a command called to run as a task, then moves it', async ({ expect }) => {
    const { session, agent, events, running } = await conversation([], sendsNow);
    session.send(send('m1', 'steps:1'));
    await waitFor(() => agent.received.length === 1);
    session.send(send('m2', 'two'));
    await waitFor(() => agent.queued().includes('m2') && called(events).includes('toolu_1'));

    let sent = false;
    const sending = session.sendNow('m2').then(() => {
      sent = true;
    });
    await new Promise((resolve) => setTimeout(resolve, 20));
    expect(sent, 'the send now waits for the command to run as a task').toBe(false);
    agent.runTask();
    await sending;
    await waitFor(() => turns(events).length === 1);
    session.stop();
    await running;

    expect(agent.backgrounded).toEqual(['toolu_1']);
    expect(agent.sentNow).toEqual([]);
    expect(turns(events)).toEqual([{ took: ['m1', 'm2'], interrupted: false }]);
  });

  it('stops nothing once the command it waited for ends', async ({ expect }) => {
    const { session, agent, events, running } = await conversation([], sendsNow);
    session.send(send('m1', 'steps:1'));
    await waitFor(() => agent.received.length === 1);
    session.send(send('m2', 'two'));
    await waitFor(() => agent.queued().includes('m2') && called(events).includes('toolu_1'));

    const sending = session.sendNow('m2');
    await new Promise((resolve) => setTimeout(resolve, 20));
    agent.step();
    await sending;
    await waitFor(() => turns(events).length === 1);
    session.stop();
    await running;

    expect(agent.backgrounded).toEqual([]);
    expect(agent.sentNow).toEqual([]);
    expect(agent.interrupts).toBe(0);
    expect(turns(events)).toEqual([{ took: ['m1', 'm2'], interrupted: false }]);
  });

  it('stops the turn once a command called runs no task within its time', async ({ expect }) => {
    const { session, agent, events, running } = await conversation([], sendsNow, {
      taskTimeout: 20,
    });
    session.send(send('m1', 'steps:1'));
    await waitFor(() => agent.received.length === 1);
    session.send(send('m2', 'two'));
    await waitFor(() => agent.queued().includes('m2') && called(events).includes('toolu_1'));

    await session.sendNow('m2');
    await waitFor(() => answers(events).includes('echo two'));
    session.stop();
    await running;

    expect(agent.backgrounded).toEqual([]);
    expect(agent.sentNow).toEqual(['m2']);
    expect(turns(events)).toEqual([
      { took: ['m1'], interrupted: true },
      { took: ['m2'], interrupted: false },
    ]);
  });

  it('stops the turn at once while the command waits for the user to allow it', async ({
    expect,
  }) => {
    const { session, agent, events, running } = await conversation([], {
      ...sendsNow,
      stepsAsk: true,
      runsTasks: 0,
    });
    session.send(send('m1', 'steps:1'));
    await waitFor(() => agent.received.length === 1);
    session.send(send('m2', 'two'));
    await waitFor(
      () =>
        agent.queued().includes('m2') &&
        events.some((event) => event.event.case === 'permissionRequest'),
    );

    await session.sendNow('m2');
    await waitFor(() => answers(events).includes('echo two'));
    session.stop();
    await running;

    expect(agent.backgrounded).toEqual([]);
    expect(agent.sentNow).toEqual(['m2']);
    expect(turns(events)).toEqual([
      { took: ['m1'], interrupted: true },
      { took: ['m2'], interrupted: false },
    ]);
  });

  it('stops the turn when the agent refuses to move the command, and says so', async ({
    expect,
  }) => {
    const { session, agent, events, logs, running } = await conversation([], {
      ...sendsNow,
      runsTasks: 0,
      refusesBackground: true,
    });
    session.send(send('m1', 'steps:1'));
    await waitFor(() => agent.received.length === 1);
    session.send(send('m2', 'two'));
    await waitFor(() => agent.queued().includes('m2') && tasks(events).includes('toolu_1'));

    await session.sendNow('m2');
    await waitFor(() => answers(events).includes('echo two'));
    session.stop();
    await running;

    expect(agent.sentNow).toEqual(['m2']);
    expect(turns(events)).toEqual([
      { took: ['m1'], interrupted: true },
      { took: ['m2'], interrupted: false },
    ]);
    expect(logs).toEqual([
      'the agent moved no task to the background: the turn under way is stopped instead',
    ]);
  });

  it('ends its wait for a command once the message is taken back', async ({ expect }) => {
    const { session, agent, events, running } = await conversation([], sendsNow);
    session.send(send('m1', 'steps:1'));
    await waitFor(() => agent.received.length === 1);
    session.send(send('m2', 'two'));
    await waitFor(() => agent.queued().includes('m2') && called(events).includes('toolu_1'));

    let sent = false;
    const sending = session.sendNow('m2').then(() => {
      sent = true;
    });
    await new Promise((resolve) => setTimeout(resolve, 20));
    expect(sent, 'the send now waits for the command to run as a task').toBe(false);
    await session.withdraw(withdraw('req-1', 'm2'));
    await sending;
    agent.step();
    await waitFor(() => turns(events).length === 1);
    session.stop();
    await running;

    const result = reply(events, 'req-1')?.result;
    expect(result?.case === 'withdrawn' && result.value.withdrawn).toBe(true);
    expect(agent.sentNow).toEqual([]);
    expect(agent.interrupts).toBe(0);
    expect(turns(events)).toEqual([{ took: ['m1'], interrupted: false }]);
  });

  it('never stops the turn for a send now asked again as the command moves', async ({ expect }) => {
    const { session, agent, events, running } = await conversation([], {
      ...sendsNow,
      runsTasks: 0,
      endsMovedIn: 200,
    });
    session.send(send('m1', 'steps:1'));
    await waitFor(() => agent.received.length === 1);
    session.send(send('m2', 'two'));
    await waitFor(() => agent.queued().includes('m2') && tasks(events).includes('toolu_1'));

    // The second comes before the call of the command moved ends: the agent finds no task to move.
    await session.sendNow('m2');
    await session.sendNow('m2');
    await waitFor(() => turns(events).length === 1);
    session.stop();
    await running;

    expect(agent.backgrounded).toEqual(['toolu_1']);
    expect(agent.sentNow).toEqual([]);
    expect(agent.interrupts).toBe(0);
    expect(turns(events)).toEqual([{ took: ['m1', 'm2'], interrupted: false }]);
  });

  it('sends now a message sent while another send now waited, once it is given', async ({
    expect,
  }) => {
    const { session, agent, events, running } = await conversation([], {
      ...sendsNow,
      admits: 20,
    });
    session.send(send('m1', 'long'));
    await waitFor(() => agent.received.length === 1);
    session.send(send('m2', 'long'));
    // The send now of m2 waits for the agent to queue it: m3 and its own send now wait behind it.
    const sending = session.sendNow('m2');
    session.send(send('m3', 'three'));
    await session.sendNow('m3');
    await sending;
    await waitFor(() => answers(events).includes('echo three'));
    session.stop();
    await running;

    expect(agent.sentNow).toEqual(['m2', 'm3']);
    expect(turns(events)).toEqual([
      { took: ['m1'], interrupted: true },
      { took: ['m2'], interrupted: true },
      { took: ['m3'], interrupted: false },
    ]);
  });

  it('waits for no queueing an agent that took over after a rewind does not tell', async ({
    expect,
  }) => {
    const { session, agent, events, running } = await conversation(
      ['one'],
      { ...sendsNow, admits: true, quietFrom: 2 },
      { queueTimeout: 60_000 },
    );
    await session.rewind(rewind('req-1', 'm1', RewindMode.CONVERSATION));
    session.send(send('m2', 'long'));
    await waitFor(() => agent.received.some((message) => String(message.uuid) === 'm2'));
    session.send(send('m3', 'three'));
    await waitFor(() => agent.queued().includes('m3'));

    await session.sendNow('m3');
    await waitFor(() => answers(events).includes('echo three'));
    session.stop();
    await running;

    expect(agent.starts).toHaveLength(2);
    expect(agent.sentNow).toEqual(['m3']);
  });
});
