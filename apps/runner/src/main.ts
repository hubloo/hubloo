import process from 'node:process';

import { forkSession, getSessionMessages, query } from '@anthropic-ai/claude-agent-sdk';

import { readCommands } from './channel.js';
import { dispatch } from './dispatch.js';
import { EventWriter } from './output.js';
import { AgentSession } from './session.js';
import { readForkLinks } from './transcripts.js';
import { claudeCodeVersion, runnerVersion } from './version.js';
import { dropWarnings, shadowedCallbackWarning, type WarningEmitter } from './warnings.js';

// The runner of one agent session: the service starts it, writes its commands on stdin and reads
// its events on stdout, in length-prefixed protobuf frames.
if (process.argv.includes('--version')) {
  process.stdout.write(`hubloo-runner ${runnerVersion} (claude code ${claudeCodeVersion})\n`);
} else {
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
  // oxlint-disable-next-line unicorn/no-process-exit -- the runner is the process, nothing else ends it
  process.exit(0);
}
