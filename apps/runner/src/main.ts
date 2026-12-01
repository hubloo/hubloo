import process from 'node:process';

import { claudeCodeVersion, runnerVersion } from './version.js';

// The runner of one agent session: the service starts it, writes its commands on stdin and reads
// its events on stdout, in length-prefixed protobuf frames. The arguments are read before anything
// else is loaded: the SDK and the session weigh most of the start of the runner, which --version
// never needs.
if (process.argv.includes('--version')) {
  process.stdout.write(`hubloo-runner ${runnerVersion} (claude code ${claudeCodeVersion})\n`);
} else {
  const { serve } = await import('./serve.js');
  await serve();
  // oxlint-disable-next-line unicorn/no-process-exit -- the runner is the process, nothing else ends it
  process.exit(0);
}
