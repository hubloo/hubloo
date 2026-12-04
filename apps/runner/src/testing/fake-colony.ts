import { chmod, mkdtemp, realpath, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';

/**
 * fakeColony writes a colony that runs script with sh into a new temporary folder, to put on the
 * PATH of an agent, and returns that folder by its real path, the one pwd -P prints in it. The
 * folder is removed once the test finishes. Executable unless asked otherwise.
 */
export async function fakeColony(
  script: string,
  onTestFinished: (cleanup: () => Promise<void>) => void,
  executable = true,
): Promise<string> {
  const folder = await realpath(await mkdtemp(path.join(tmpdir(), 'hubloo-colony-')));
  onTestFinished(() => rm(folder, { recursive: true, force: true }));
  const file = path.join(folder, 'colony');
  await writeFile(file, `#!/bin/sh\n${script}\n`);
  await chmod(file, executable ? 0o755 : 0o644);
  return folder;
}
