import type { Command, Start } from './gen/hubloo/runner/v1/runner_pb.js';
import type { AgentSession } from './session.js';

/**
 * Hands each command of the service to the session: the first must be Start, which runs the agent
 * in the background; the others drive it. Returns once the commands have ended and the agent has
 * stopped.
 */
export async function dispatch(
  commands: AsyncIterable<Command>,
  session: AgentSession,
): Promise<void> {
  let running: Promise<void> | undefined;
  for await (const { command } of commands) {
    switch (command.case) {
      case 'start': {
        running ??= session.run(command.value satisfies Start);
        break;
      }
      case 'send': {
        session.send(command.value);
        break;
      }
      case 'interrupt': {
        await session.interrupt();
        break;
      }
      case 'permissionDecision': {
        session.decide(command.value);
        break;
      }
      case 'toolResult': {
        session.answer(command.value);
        break;
      }
      case 'setPermissionMode': {
        await session.setPermissionMode(command.value.mode);
        break;
      }
      case 'setModel': {
        await session.setModel(command.value.model);
        break;
      }
      case 'stop': {
        session.stop();
        break;
      }
      case undefined: {
        break;
      }
    }
  }
  session.stop();
  await running;
}
