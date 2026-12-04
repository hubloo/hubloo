import type { Command, Start } from './gen/hubloo/runner/v1/runner_pb.js';
import type { AgentSession } from './session.js';

/**
 * Hands each command of the service to the session: the first must be Start, which runs the agent
 * in the background; the others drive it. Returns once the agent has stopped: when the run ends,
 * the session has said Exited and no command matters any more; when the commands end, the service
 * is gone, and the session is ended; when they cannot be read, the session fails.
 */
export async function dispatch(
  commands: AsyncIterable<Command>,
  session: AgentSession,
): Promise<void> {
  const iterator = commands[Symbol.asyncIterator]();
  let exited: Promise<'exited'> | undefined;
  for (;;) {
    const next = iterator.next();
    let result: IteratorResult<Command> | 'exited';
    try {
      result = await (exited === undefined ? next : Promise.race([next, exited]));
    } catch (error: unknown) {
      // A frame that cannot be read leaves the commands out of step: the session cannot go on.
      await session.fail(
        `read a command: ${error instanceof Error ? error.message : String(error)}`,
      );
      return;
    }
    if (result === 'exited') {
      return;
    }
    if (result.done === true) {
      break;
    }
    const { command } = result.value;
    if (command.case === 'start') {
      // The session runs only the first Start; it reports the end of the run itself.
      exited ??= session.run(command.value satisfies Start).then(() => 'exited' as const);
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
    // A stop and a send now wait for the agent to have the messages sent before them: the session
    // holds the messages sent after them meanwhile, and the other commands need not wait.
    case 'interrupt': {
      void session.interrupt(command.value.queuedIds).catch(() => {});
      break;
    }
    case 'sendNow': {
      void session.sendNow(command.value.messageId).catch(() => {});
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
    // A request answers with its Reply when it is done: the commands after it need not wait.
    case 'listModels': {
      void session.listModels(command.value.requestId);
      break;
    }
    case 'listCommands': {
      void session.listCommands(command.value.requestId);
      break;
    }
    case 'rewind': {
      void session.rewind(command.value);
      break;
    }
    case 'fork': {
      void session.fork(command.value);
      break;
    }
    case 'withdraw': {
      void session.withdraw(command.value);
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
