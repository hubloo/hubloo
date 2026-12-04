import { create } from '@bufbuild/protobuf';
import { describe, it, vi } from 'vitest';

import { dispatch } from './dispatch.js';
import { type Command, CommandSchema, type Event } from './gen/hubloo/runner/v1/runner_pb.js';
import { AgentSession } from './session.js';
import { fakeQuery } from './testing/fake-query.js';

async function* stream(commands: Command[], open = false): AsyncGenerator<Command> {
  for (const command of commands) {
    await Promise.resolve();
    yield command;
  }
  if (open) {
    // A service that keeps stdin open and sends nothing more.
    await new Promise(() => {});
  }
}

describe.concurrent('dispatch', () => {
  it('starts the session, drives it, then waits for it to end', async ({ expect }) => {
    const { sdk, agent } = fakeQuery();
    const events: Event[] = [];
    const session = new AgentSession(sdk, (event) => events.push(event), {});

    await dispatch(
      stream([
        create(CommandSchema, { command: { case: 'start', value: { cwd: '/work' } } }),
        create(CommandSchema, { command: { case: 'start', value: { cwd: '/ignored' } } }),
        create(CommandSchema, { command: { case: 'send', value: { id: 'm1', text: 'hi' } } }),
        create(CommandSchema, { command: { case: 'interrupt', value: {} } }),
        create(CommandSchema, { command: { case: 'setPermissionMode', value: { mode: 'plan' } } }),
        create(CommandSchema, {
          command: { case: 'setModel', value: { model: 'claude-haiku-5-5' } },
        }),
        create(CommandSchema, {
          command: { case: 'permissionDecision', value: { requestId: 'none' } },
        }),
        create(CommandSchema, {
          command: { case: 'toolResult', value: { invocationId: 'none' } },
        }),
        create(CommandSchema, { command: { case: 'listModels', value: { requestId: 'r1' } } }),
        create(CommandSchema, { command: { case: 'listCommands', value: { requestId: 'r2' } } }),
        create(CommandSchema, {
          command: { case: 'rewind', value: { requestId: 'r3', messageId: 'm1', mode: 3 } },
        }),
        create(CommandSchema, {
          command: { case: 'fork', value: { requestId: 'r4', messageId: 'm1' } },
        }),
        create(CommandSchema, {
          command: { case: 'withdraw', value: { requestId: 'r5', messageId: 'm1' } },
        }),
        create(CommandSchema, { command: { case: undefined } }),
        create(CommandSchema, { command: { case: 'stop', value: {} } }),
      ]),
      session,
    );

    expect(agent.options?.cwd).toBe('/work');
    // The list of the commands asks an agent aside, with a command, what the agent announces.
    expect(agent.received.map((message) => message.message.content)).toEqual(['hi', '/cost']);
    expect(agent.interrupts).toBe(1);
    expect(agent.modes).toEqual(['plan']);
    expect(agent.models).toEqual(['claude-haiku-5-5']);
    // The requests run side by side: the list of the commands, which asks an agent aside, may come
    // after the others.
    expect(
      events
        .flatMap((event) => (event.event.case === 'reply' ? [event.event.value.requestId] : []))
        .toSorted(),
    ).toEqual(['r1', 'r2', 'r3', 'r4', 'r5']);
    expect(events.at(-1)?.event.case).toBe('exited');
  });

  it('hands a stop its queued messages, and a send now its message', async ({ expect }) => {
    const { sdk } = fakeQuery();
    const session = new AgentSession(sdk, () => {}, {});
    const interrupt = vi.spyOn(session, 'interrupt');
    const sendNow = vi.spyOn(session, 'sendNow');

    await dispatch(
      stream([
        create(CommandSchema, { command: { case: 'start', value: {} } }),
        create(CommandSchema, { command: { case: 'interrupt', value: { queuedIds: ['m2'] } } }),
        create(CommandSchema, { command: { case: 'sendNow', value: { messageId: 'm3' } } }),
        create(CommandSchema, { command: { case: 'stop', value: {} } }),
      ]),
      session,
    );

    expect(interrupt.mock.calls).toEqual([[['m2']]]);
    expect(sendNow.mock.calls).toEqual([['m3']]);
  });

  it('lets the other commands through while a stop or a send now waits', async ({ expect }) => {
    const { sdk, agent } = fakeQuery();
    const session = new AgentSession(sdk, () => {}, {});
    vi.spyOn(session, 'interrupt').mockReturnValue(new Promise(() => {}));
    vi.spyOn(session, 'sendNow').mockReturnValue(new Promise(() => {}));

    await dispatch(
      stream([
        create(CommandSchema, { command: { case: 'start', value: {} } }),
        create(CommandSchema, { command: { case: 'interrupt', value: {} } }),
        create(CommandSchema, { command: { case: 'sendNow', value: { messageId: 'm1' } } }),
        create(CommandSchema, { command: { case: 'setPermissionMode', value: { mode: 'plan' } } }),
        create(CommandSchema, { command: { case: 'stop', value: {} } }),
      ]),
      session,
    );

    expect(agent.modes).toEqual(['plan']);
  });

  it('returns at once when no Start came', async ({ expect }) => {
    const { sdk, agent } = fakeQuery();
    const events: Event[] = [];
    const session = new AgentSession(sdk, (event) => events.push(event), {});

    await dispatch(stream([]), session);

    expect(agent.options).toBeUndefined();
    expect(events).toEqual([]);
  });

  it('goes on when the agent refuses a control', async ({ expect }) => {
    const { sdk, agent } = fakeQuery({ failControls: true });
    const events: Event[] = [];
    const session = new AgentSession(sdk, (event) => events.push(event), {});

    await dispatch(
      stream([
        create(CommandSchema, { command: { case: 'start', value: {} } }),
        create(CommandSchema, { command: { case: 'send', value: { id: 'm1', text: 'hi' } } }),
        create(CommandSchema, { command: { case: 'interrupt', value: {} } }),
        create(CommandSchema, { command: { case: 'setPermissionMode', value: { mode: 'plan' } } }),
        create(CommandSchema, {
          command: { case: 'setModel', value: { model: 'claude-haiku-5-5' } },
        }),
      ]),
      session,
    );

    expect(agent.modes).toEqual(['plan']);
    expect(agent.models).toEqual(['claude-haiku-5-5']);
    expect(agent.received).toHaveLength(1);
    const exited = events.at(-1)?.event;
    expect(exited?.case === 'exited' && exited.value.reason).toBe('done');
  });

  it('returns once the agent has exited, though the commands go on', async ({ expect }) => {
    for (const text of ['fail', 'hi']) {
      const { sdk } = fakeQuery();
      const events: Event[] = [];
      const session = new AgentSession(sdk, (event) => events.push(event), {});
      const commands = [
        create(CommandSchema, { command: { case: 'start', value: {} } }),
        create(CommandSchema, { command: { case: 'send', value: { id: 'm1', text } } }),
      ];
      if (text !== 'fail') {
        commands.push(create(CommandSchema, { command: { case: 'stop', value: {} } }));
      }

      await dispatch(stream(commands, true), session);

      expect(events.at(-1)?.event.case).toBe('exited');
    }
  });

  it('fails the session when a command cannot be read', async ({ expect }) => {
    for (const started of [true, false]) {
      const { sdk, agent } = fakeQuery({ lingers: true });
      const events: Event[] = [];
      const session = new AgentSession(sdk, (event) => events.push(event), {});
      async function* broken(): AsyncGenerator<Command> {
        if (started) {
          yield create(CommandSchema, { command: { case: 'start', value: {} } });
        }
        await Promise.resolve();
        throw new RangeError('a frame of 99999999999 bytes exceeds the limit');
      }

      await dispatch(broken(), session);

      const exits = events.filter((event) => event.event.case === 'exited');
      expect(exits).toHaveLength(1);
      expect(exits[0]?.event.value).toMatchObject({
        reason: 'failed',
        error: 'read a command: a frame of 99999999999 bytes exceeds the limit',
      });
      expect(agent.closes).toBe(started ? 1 : 0);
    }
  });
});
