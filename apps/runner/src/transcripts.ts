import { createReadStream } from 'node:fs';
import { readdir } from 'node:fs/promises';
import path from 'node:path';
import { createInterface } from 'node:readline';

/** Where an entry a fork copied comes from: the session forked, and the entry there. */
export interface ForkLink {
  sessionId: string;
  messageUuid: string;
}

/**
 * Reads where the entries of a session of Claude Code a fork copied come from, by their identifier
 * in the session: a fork gives the entries it copies new identifiers, and keeps the original in
 * forkedFrom, which the messages the SDK reads back leave out. Empty when the session is not found.
 */
export type ForkLinkReader = (
  sessionId: string,
  configDirectory: string,
  cwd: string,
) => Promise<Map<string, ForkLink>>;

const uuid = /^[\da-f]{8}-[\da-f]{4}-[\da-f]{4}-[\da-f]{4}-[\da-f]{12}$/i;

/**
 * Reads the fork links of a session from its transcript, in the projects of configDirectory: in
 * the folder of the working directory cwd first, then in those of the others, as when the session
 * was started elsewhere. A session is named by a UUID, which never leaves the projects folder.
 */
export const readForkLinks: ForkLinkReader = async (sessionId, configDirectory, cwd) => {
  if (!uuid.test(sessionId)) {
    throw new Error(`${sessionId} is not the identifier of a session`);
  }
  const projects = path.join(configDirectory, 'projects');
  const file = `${sessionId}.jsonl`;
  const links = new Map<string, ForkLink>();
  const lines = await transcript(path.join(projects, projectFolder(cwd), file));
  for await (const line of lines ?? (await search(projects, file)) ?? []) {
    const link = forkLink(line);
    if (link !== undefined) {
      links.set(link.uuid, link.from);
    }
  }
  return links;
};

/** The folder of the projects Claude Code keeps the sessions of a working directory in. */
function projectFolder(cwd: string): string {
  return cwd.replaceAll(/[^\dA-Za-z]/g, '-');
}

/** The lines of the transcript in any folder of the projects, undefined when none holds it. */
async function search(projects: string, file: string): Promise<AsyncIterable<string> | undefined> {
  let folders: string[];
  try {
    folders = await readdir(projects);
  } catch (error: unknown) {
    if (missing(error)) {
      return undefined;
    }
    throw error;
  }
  for (const folder of folders) {
    const lines = await transcript(path.join(projects, folder, file));
    if (lines !== undefined) {
      return lines;
    }
  }
  return undefined;
}

/**
 * The lines of a transcript, read one at a time, undefined when the file does not exist; any other
 * failure to read it is an error.
 */
async function transcript(file: string): Promise<AsyncIterable<string> | undefined> {
  const stream = createReadStream(file, { encoding: 'utf8' });
  try {
    await new Promise<void>((resolve, reject) => {
      stream.once('open', () => {
        resolve();
      });
      stream.once('error', reject);
    });
  } catch (error: unknown) {
    stream.destroy();
    if (missing(error)) {
      return undefined;
    }
    throw error;
  }
  return createInterface({ input: stream, crlfDelay: Infinity });
}

function missing(error: unknown): boolean {
  const code = (error as { code?: unknown } | undefined)?.code;
  return code === 'ENOENT' || code === 'ENOTDIR';
}

/** The fork link of a line of a transcript, undefined when it has none or is not JSON. */
function forkLink(line: string): { uuid: string; from: ForkLink } | undefined {
  // Only the lines a fork copied are parsed: the others may be long.
  if (!line.includes('"forkedFrom"')) {
    return undefined;
  }
  let entry: unknown;
  try {
    entry = JSON.parse(line);
  } catch {
    return undefined;
  }
  if (typeof entry !== 'object' || entry === null) {
    return undefined;
  }
  const { uuid: entryUuid, forkedFrom } = entry as { uuid?: unknown; forkedFrom?: unknown };
  if (typeof entryUuid !== 'string' || typeof forkedFrom !== 'object' || forkedFrom === null) {
    return undefined;
  }
  const { sessionId, messageUuid } = forkedFrom as { sessionId?: unknown; messageUuid?: unknown };
  // The session forked names the next transcript read: anything but a UUID is not followed.
  if (typeof sessionId !== 'string' || !uuid.test(sessionId) || typeof messageUuid !== 'string') {
    return undefined;
  }
  return { uuid: entryUuid, from: { sessionId, messageUuid } };
}
