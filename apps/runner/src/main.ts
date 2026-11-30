import process from 'node:process';

import { query } from '@anthropic-ai/claude-agent-sdk';

import { eventFrame, readCommands } from './channel.js';
import { dispatch } from './dispatch.js';
import { AgentSession } from './session.js';
import { claudeCodeVersion, runnerVersion } from './version.js';

// The runner of one agent session: the service starts it, writes its commands on stdin and reads
// its events on stdout, in length-prefixed protobuf frames.
if (process.argv.includes('--version')) {
  process.stdout.write(`hubloo-runner ${runnerVersion} (claude code ${claudeCodeVersion})\n`);
} else {
  const session = new AgentSession(
    query,
    (event) => process.stdout.write(eventFrame(event)),
    process.env,
  );
  await dispatch(readCommands(process.stdin as AsyncIterable<Uint8Array>), session);
}
