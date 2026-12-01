import process from 'node:process';

import { forkSession, getSessionMessages, query } from '@anthropic-ai/claude-agent-sdk';

import { readCommands } from './channel.js';
import { dispatch } from './dispatch.js';
import { EventWriter } from './output.js';
import { AgentSession } from './session.js';
import { readForkLinks } from './transcripts.js';
import { dropWarnings, shadowedCallbackWarning, type WarningEmitter } from './warnings.js';

/**
 * Serves one agent session: reads the commands of the service on stdin and writes the events of
 * the session on stdout, in length-prefixed protobuf frames, until the session ends.
 */
export async function serve(): Promise<void> {
  dropWarnings(process as unknown as WarningEmitter, [shadowedCallbackWarning]);
  const writer = new EventWriter(process.stdout);
  const session = new AgentSession(
    { query, getSessionMessages, forkSession, forkLinks: readForkLinks },
    (event) => {
      void writer.write(event);
    },
    process.env,
  );
  await dispatch(readCommands(process.stdin as AsyncIterable<Uint8Array>), session);
  // The read of stdin may still be pending and keep the process alive: exit once every event
  // written has reached stdout.
  await writer.drained();
}
