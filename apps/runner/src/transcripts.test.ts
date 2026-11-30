import { mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';

import { describe, it } from 'vitest';

import { readForkLinks } from './transcripts.js';

const source = '22222222-2222-4222-8222-000000000001';
const fork = '22222222-2222-4222-8222-000000000002';
const other = '22222222-2222-4222-8222-000000000003';

/** A configuration folder of Claude Code with the transcripts given, by folder and session. */
async function config(transcripts: Record<string, Record<string, unknown[]>>): Promise<string> {
  const directory = await mkdtemp(path.join(tmpdir(), 'runner-transcripts-'));
  for (const [folder, sessions] of Object.entries(transcripts)) {
    await mkdir(path.join(directory, 'projects', folder), { recursive: true });
    for (const [sessionId, lines] of Object.entries(sessions)) {
      const text = lines
        .map((line) => (typeof line === 'string' ? line : JSON.stringify(line)))
        .join('\n');
      await writeFile(path.join(directory, 'projects', folder, `${sessionId}.jsonl`), `${text}\n`);
    }
  }
  return directory;
}

const link = (uuid: string, sessionId: string, messageUuid: string) => ({
  type: 'user',
  uuid,
  forkedFrom: { sessionId, messageUuid },
});

describe.concurrent('readForkLinks', () => {
  it('reads where the entries a fork copied come from', async ({ expect }) => {
    // As Claude Code writes a fork: each entry copied under a new uuid, the original in forkedFrom.
    const directory = await config({
      '-tmp-other': { [source]: [{ type: 'user', uuid: 'u1' }] },
      '-tmp-repo': {
        [fork]: [
          { type: 'custom-title', customTitle: 'fork' },
          {
            type: 'user',
            uuid: 'c1',
            sessionId: fork,
            message: { role: 'user', content: 'one' },
            forkedFrom: { sessionId: source, messageUuid: 'u1' },
          },
          {
            type: 'assistant',
            uuid: 'c2',
            parentUuid: 'c1',
            forkedFrom: { sessionId: source, messageUuid: 'a1' },
          },
          '{"forkedFrom": not json',
          { type: 'user', uuid: 'c3', forkedFrom: { sessionId: source } },
          { type: 'user', uuid: 'c4', forkedFrom: source },
          { type: 'user', forkedFrom: { sessionId: source, messageUuid: 'u2' } },
          link('c5', '../../etc/passwd', 'u3'),
          'null',
          { type: 'user', uuid: 'n1', message: { role: 'user', content: 'mentions "forkedFrom"' } },
        ],
      },
    });

    const links = await readForkLinks(fork, directory, '/tmp/elsewhere');

    expect(Object.fromEntries(links)).toEqual({
      c1: { sessionId: source, messageUuid: 'u1' },
      c2: { sessionId: source, messageUuid: 'a1' },
    });
    await rm(directory, { recursive: true });
  });

  it('reads the transcript in the folder of the working directory first', async ({ expect }) => {
    const directory = await config({
      '-a-stale-copy': { [fork]: [link('c1', source, 'stale')] },
      '-tmp-repo': { [fork]: [link('c1', source, 'u1')] },
    });

    const links = await readForkLinks(fork, directory, '/tmp/repo');

    expect(links.get('c1')?.messageUuid).toBe('u1');
    await rm(directory, { recursive: true });
  });

  it('has no link for a session that is not a fork, or not found', async ({ expect }) => {
    const directory = await config({ '-tmp-repo': { [source]: [{ type: 'user', uuid: 'u1' }] } });

    const found = await Promise.all([
      readForkLinks(source, directory, '/tmp/repo'),
      readForkLinks(other, directory, '/tmp/repo'),
      readForkLinks(source, path.join(directory, 'missing'), '/tmp/repo'),
    ]);

    expect(found.map((links) => links.size)).toEqual([0, 0, 0]);
    await rm(directory, { recursive: true });
  });

  it('refuses what is not a session, and a transcript it cannot read', async ({ expect }) => {
    const directory = await config({ '-tmp-repo': {} });
    await mkdir(path.join(directory, 'projects', '-tmp-repo', `${fork}.jsonl`));

    await expect(readForkLinks('../fork', directory, '/tmp/repo')).rejects.toThrow(
      '../fork is not the identifier of a session',
    );
    await expect(readForkLinks(fork, directory, '/tmp/repo')).rejects.toThrow('EISDIR');
    await rm(directory, { recursive: true });
  });
});
