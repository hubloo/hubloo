import type { Command, Start } from './gen/hubloo/runner/v1/runner_pb.js';
import type { AgentSession } from './session.js';

/**
 * Hands each command of the service to the session: the first must be Start, which runs the agent
 * in the background; the others drive it. When the commands end, the service is gone: it ends the
 * session and returns once the agent has stopped.
 */
export async function dispatch(
  commands: AsyncIterable<Command>,
  session: AgentSession,
): Promise<void> {
  for await (const { command } of commands) {
    if (command.case === 'start') {
      // The session runs only the first Start; it reports the end of the run itself.
      void session.run(command.value satisfies Start);
      continue;
    }
    try {
      await handle(command, session);
    } catch {
      // A control the agent refuses, or one sent once it has exited, changes nothing: the session
      // goes on, and it reports its own end with Exited.
    }
  }
  await session.end();
}

/** Hands a command other than Start to the session. */
async function handle(
  command: Exclude<Command['command'], { case: 'start' }>,
  session: AgentSession,
): Promise<void> {
  switch (command.case) {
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
