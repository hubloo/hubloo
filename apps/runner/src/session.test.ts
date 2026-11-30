import { create } from '@bufbuild/protobuf';
import { describe, it } from 'vitest';

import {
  type Event,
  PermissionDecisionSchema,
  SendSchema,
  StartSchema,
} from './gen/hubloo/runner/v1/runner_pb.js';
import { AgentSession } from './session.js';
import { fakeQuery } from './testing/fake-query.js';

function setup() {
  const { start, agent } = fakeQuery();
  const events: Event[] = [];
  const session = new AgentSession(start, (event) => events.push(event), {
    PATH: '/bin',
    KEEP: 'runner',
  });
  return { session, agent, events };
}

const send = (id: string, text: string) => create(SendSchema, { id, text });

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
      env: { PATH: '/bin', KEEP: 'session', ANTHROPIC_BASE_URL: 'https://proxy' },
      systemPrompt: { type: 'preset', preset: 'claude_code', append: 'Name the session.' },
    });
  });

  it('asks no permission in bypass mode', async ({ expect }) => {
    const { session, agent } = setup();
    session.stop();

    await session.run(create(StartSchema, { permissionMode: 'bypassPermissions' }));

    expect(agent.options).not.toHaveProperty('canUseTool');
  });

  it('leaves out the settings Start does not give', async ({ expect }) => {
    const { session, agent } = setup();
    session.stop();

    await session.run(create(StartSchema, { effort: 'loud', permissionMode: 'reckless' }));

    expect(agent.options).not.toHaveProperty('resume');
    expect(agent.options).not.toHaveProperty('model');
    expect(agent.options).not.toHaveProperty('effort');
    expect(agent.options).not.toHaveProperty('permissionMode');
  });

  it('says ready, relays the messages of the agent, then says it is done', async ({ expect }) => {
    const { session, events } = setup();
    session.send(send('msg-1', 'hello'));
    session.stop();

    await session.run(create(StartSchema));

    expect(events.map((event) => event.event.case)).toEqual(['ready', 'agentMessage', 'exited']);
    const relayed = events[1]?.event;
    expect(relayed?.case === 'agentMessage' && relayed.value.json).toContain('echo hello');
    const exited = events[2]?.event;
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
  });

  it('says it failed when the agent fails', async ({ expect }) => {
    const { session, events } = setup();
    session.send(send('msg-1', 'fail'));

    await session.run(create(StartSchema));

    const exited = events.at(-1)?.event;
    expect(exited?.case === 'exited' && exited.value).toMatchObject({
      reason: 'failed',
      error: 'the agent failed',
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

  it('interrupts, changes the mode and the model of the running agent', async ({ expect }) => {
    const { session, agent } = setup();
    const running = session.run(create(StartSchema));

    await session.interrupt();
    await session.setPermissionMode('plan');
    await session.setPermissionMode('reckless');
    await session.setModel('claude-sonnet-5-5');
    await session.setModel('');
    session.stop();
    await running;

    expect(agent.interrupts).toBe(1);
    expect(agent.modes).toEqual(['plan']);
    expect(agent.models).toEqual(['claude-sonnet-5-5', undefined]);
  });
});
