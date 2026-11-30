import process from 'node:process';

import { encodeFrame, FrameDecoder } from './framing.js';
import { runnerVersion } from './version.js';

// The runner of one agent session. The service starts it and talks to it in frames on stdin and
// stdout; until the session protocol lands, it answers each frame with the same bytes.
if (process.argv.includes('--version')) {
  process.stdout.write(`hubloo-runner ${runnerVersion}\n`);
} else {
  const decoder = new FrameDecoder();
  for await (const chunk of process.stdin) {
    for (const payload of decoder.push(chunk as Uint8Array)) {
      process.stdout.write(encodeFrame(payload));
    }
  }
}
