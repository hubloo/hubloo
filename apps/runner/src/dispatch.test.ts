import { create } from '@bufbuild/protobuf';
import { describe, it } from 'vitest';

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
    const { start, agent } = fakeQuery();
    const events: Event[] = [];
    const session = new AgentSession(start, (event) => events.push(event), {});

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
        create(CommandSchema, { command: { case: undefined } }),
        create(CommandSchema, { command: { case: 'stop', value: {} } }),
      ]),
      session,
    );

    expect(agent.options?.cwd).toBe('/work');
    expect(agent.received).toHaveLength(1);
    expect(agent.interrupts).toBe(1);
    expect(agent.modes).toEqual(['plan']);
    expect(agent.models).toEqual(['claude-haiku-5-5']);
    expect(events.at(-1)?.event.case).toBe('exited');
  });

  it('returns at once when no Start came', async ({ expect }) => {
    const { start, agent } = fakeQuery();
    const events: Event[] = [];
    const session = new AgentSession(start, (event) => events.push(event), {});

    await dispatch(stream([]), session);

    expect(agent.options).toBeUndefined();
    expect(events).toEqual([]);
  });

  it('goes on when the agent refuses a control', async ({ expect }) => {
    const { start, agent } = fakeQuery({ failControls: true });
    const events: Event[] = [];
    const session = new AgentSession(start, (event) => events.push(event), {});

    await dispatch(
      stream([
        create(CommandSchema, { command: { case: 'start', value: {} } }),
        create(CommandSchema, { command: { case: 'interrupt', value: {} } }),
        create(CommandSchema, { command: { case: 'setPermissionMode', value: { mode: 'plan' } } }),
        create(CommandSchema, {
          command: { case: 'setModel', value: { model: 'claude-haiku-5-5' } },
        }),
        create(CommandSchema, { command: { case: 'send', value: { id: 'm1', text: 'hi' } } }),
      ]),
      session,
    );

    expect(agent.interrupts).toBe(1);
    expect(agent.received).toHaveLength(1);
    const exited = events.at(-1)?.event;
    expect(exited?.case === 'exited' && exited.value.reason).toBe('done');
  });

  it('returns once the agent has exited, though the commands go on', async ({ expect }) => {
    for (const text of ['fail', 'hi']) {
      const { start } = fakeQuery();
      const events: Event[] = [];
      const session = new AgentSession(start, (event) => events.push(event), {});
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
      const { start, agent } = fakeQuery({ lingers: true });
      const events: Event[] = [];
      const session = new AgentSession(start, (event) => events.push(event), {});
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
