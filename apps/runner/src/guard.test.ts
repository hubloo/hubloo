import path from 'node:path';

import type {
  HookCallbackMatcher,
  HookInput,
  PostToolUseHookInput,
  PreToolUseHookInput,
} from '@anthropic-ai/claude-agent-sdk';
import { describe, it } from 'vitest';

import { colonyGuard, execGuard, type GuardExec, type GuardRun, guardTimeout } from './guard.js';
import { fakeColony } from './testing/fake-colony.js';

const inColony = { HUBLOO_COLONY_ENVIRONMENT: 'fix-login', PATH: '/usr/bin' };

const refusal = {
  allowed: false,
  rule: 'git-sync',
  message: 'git pull is done by Colony → colony sync, then git rebase onto the default branch',
  instead: ['colony sync'],
};

function bash(command: unknown, cwd = '/work/envs/fix-login'): PreToolUseHookInput {
  return {
    hook_event_name: 'PreToolUse',
    session_id: 'sess-1',
    transcript_path: '/work/sess-1.jsonl',
    cwd,
    tool_name: 'Bash',
    tool_input: { command },
    tool_use_id: 'tool-1',
  };
}

/** A call of the Monitor tool, which runs its command to watch what it prints. */
function monitor(toolInput: Record<string, unknown>, cwd = '/work/envs/fix-login') {
  return {
    ...bash('', cwd),
    tool_name: 'Monitor',
    tool_input: { description: 'the tests', timeout_ms: 300_000, ...toolInput },
  };
}

function deny(reason: unknown) {
  return {
    hookSpecificOutput: {
      hookEventName: 'PreToolUse',
      permissionDecision: 'deny',
      permissionDecisionReason: reason,
    },
  };
}

/** Calls the hook of a guard as Claude Code does before a tool runs. */
async function judge(guard: HookCallbackMatcher | undefined, input: HookInput) {
  const hook = guard?.hooks[0];
  if (hook === undefined) {
    throw new Error('no guard');
  }
  return hook(input, 'tool-1', { signal: new AbortController().signal });
}

/** An exec that answers every run with result, and keeps what it was asked. */
function answering(result: GuardRun) {
  const asked: Parameters<GuardExec>[] = [];
  const run: GuardExec = (...call) => {
    asked.push(call);
    return Promise.resolve(result);
  };
  return { run, asked };
}

const verdict = (code: number, printed: unknown): GuardRun => ({
  code,
  stdout: `${JSON.stringify(printed)}\n`,
  stderr: '',
});

describe.concurrent('colonyGuard', () => {
  it('guards only an agent working in a Colony environment', ({ expect }) => {
    expect(colonyGuard({ PATH: '/usr/bin' }, '/work')).toBeUndefined();
    expect(colonyGuard({ HUBLOO_COLONY_ENVIRONMENT: '' }, '/work')).toBeUndefined();
    const guard = colonyGuard(inColony, '/work');
    expect(guard?.matcher).toBe('Bash|Monitor');
    expect(guard?.hooks).toHaveLength(1);
  });

  it('gives colony guard ten seconds, as colony hooks install does', ({ expect }) => {
    expect(guardTimeout).toBe(10_000);
  });

  it('gives an allowed command no decision, so the permissions of Claude Code apply', async ({
    expect,
  }) => {
    const { run, asked } = answering(verdict(0, { allowed: true }));

    const answer = await judge(colonyGuard(inColony, '/work', run), bash('git status'));

    expect(answer).toEqual({});
    expect(asked.map(([file, arguments_]) => [file, ...arguments_])).toEqual([
      ['colony', 'guard', '--json', '--', 'git status'],
    ]);
  });

  it('denies a refused command with the message of the guard', async ({ expect }) => {
    const { run } = answering(verdict(2, refusal));

    const answer = await judge(colonyGuard(inColony, '/work', run), bash('git pull'));

    expect(answer).toEqual(deny(refusal.message));
  });

  it('names the rule of a refusal that carries no message', async ({ expect }) => {
    const ruled = answering(verdict(2, { allowed: false, rule: 'heavy-tool' }));
    const bare = answering(verdict(2, { allowed: false }));

    expect(await judge(colonyGuard(inColony, '/work', ruled.run), bash('make'))).toEqual(
      deny('colony guard refuses this command (heavy-tool)'),
    );
    expect(await judge(colonyGuard(inColony, '/work', bare.run), bash('make'))).toEqual(
      deny('colony guard refuses this command (no rule named)'),
    );
  });

  it('judges in the folder of the agent, else that of the session, with its environment', async ({
    expect,
  }) => {
    const { run, asked } = answering(verdict(0, { allowed: true }));
    const guard = colonyGuard(inColony, '/work', run);

    await judge(guard, bash('ls', '/work/.worktrees/api'));
    await judge(guard, bash('ls', ''));

    expect(asked.map((call) => call[2])).toEqual([
      { cwd: '/work/.worktrees/api', env: inColony, timeout: guardTimeout },
      { cwd: '/work', env: inColony, timeout: guardTimeout },
    ]);
  });

  it('leaves another tool and an empty command alone', async ({ expect }) => {
    const { run, asked } = answering({ failed: 'never asked' });
    const guard = colonyGuard(inColony, '/work', run);
    const read: PreToolUseHookInput = {
      ...bash('ls'),
      tool_name: 'Read',
      tool_input: { file_path: '/work/a' },
    };
    const after: PostToolUseHookInput = {
      ...bash('make'),
      hook_event_name: 'PostToolUse',
      tool_response: '',
    };

    expect(await judge(guard, read)).toEqual({});
    expect(await judge(guard, after)).toEqual({});
    expect(await judge(guard, bash('  \n'))).toEqual({});
    expect(asked).toEqual([]);
  });

  it('judges the command a Monitor runs as a command of Bash', async ({ expect }) => {
    const { run, asked } = answering(verdict(2, refusal));
    const guard = colonyGuard(inColony, '/work', run);

    const answer = await judge(guard, monitor({ command: 'git pull --rebase' }, '/work/api'));

    expect(answer).toEqual(deny(refusal.message));
    expect(asked).toEqual([
      [
        'colony',
        ['guard', '--json', '--', 'git pull --rebase'],
        { cwd: '/work/api', env: inColony, timeout: guardTimeout },
      ],
    ]);
  });

  it('leaves alone a Monitor that watches a WebSocket, or runs an empty command', async ({
    expect,
  }) => {
    const { run, asked } = answering({ failed: 'never asked' });
    const guard = colonyGuard(inColony, '/work', run);

    expect(await judge(guard, monitor({ ws: { url: 'wss://example.com/events' } }))).toEqual({});
    expect(await judge(guard, monitor({ command: ' ' }))).toEqual({});
    expect(asked).toEqual([]);
  });

  it('denies a call that holds no command to judge', async ({ expect }) => {
    const { run, asked } = answering(verdict(0, { allowed: true }));
    const guard = colonyGuard(inColony, '/work', run);

    expect(await judge(guard, bash(42))).toEqual(
      deny('the Bash tool gave colony guard no command to judge'),
    );
    expect(await judge(guard, { ...bash(''), tool_input: 'make' })).toEqual(
      deny('the Bash tool gave colony guard no command to judge'),
    );
    expect(await judge(guard, monitor({}))).toEqual(
      deny('the Monitor tool gave colony guard no command to judge'),
    );
    expect(
      await judge(guard, monitor({ command: ['make'], ws: { url: 'wss://example.com' } })),
    ).toEqual(deny('the Monitor tool gave colony guard no command to judge'));
    expect(asked).toEqual([]);
  });

  it.for([
    {
      name: 'not found',
      run: answering({ failed: 'spawn colony ENOENT' }).run,
      reason: 'colony guard did not answer (spawn colony ENOENT)',
    },
    {
      name: 'rejecting',
      run: (() => Promise.reject(new Error('spawn colony EPERM'))) satisfies GuardExec,
      reason: 'colony guard did not answer (spawn colony EPERM)',
    },
    {
      name: 'throwing',
      run: (() => {
        // oxlint-disable-next-line typescript/only-throw-error -- a value that is no Error
        throw 'spawn EACCES';
      }) satisfies GuardExec,
      reason: 'colony guard did not answer (spawn EACCES)',
    },
    {
      name: 'failing to read the folder',
      run: answering({ code: 4, stdout: '', stderr: 'read the current folder: gone\n' }).run,
      reason: 'colony guard did not answer (it exited with code 4: read the current folder: gone)',
    },
    {
      name: 'exiting silently',
      run: answering({ code: 1, stdout: '', stderr: '' }).run,
      reason: 'colony guard did not answer (it exited with code 1)',
    },
    {
      name: 'printing no JSON',
      run: answering({ code: 0, stdout: 'allowed\n', stderr: '' }).run,
      reason: 'colony guard printed no verdict (allowed)',
    },
    {
      name: 'printing nothing',
      run: answering({ code: 0, stdout: '', stderr: '' }).run,
      reason: 'colony guard printed no verdict (nothing)',
    },
    {
      name: 'printing no boolean allowed',
      run: answering(verdict(0, { allowed: 'yes' })).run,
      reason: 'colony guard printed no verdict ({"allowed":"yes"})',
    },
    {
      name: 'printing a list',
      run: answering(verdict(0, [true])).run,
      reason: 'colony guard printed no verdict ([true])',
    },
    {
      name: 'allowing with the code of a refusal',
      run: answering(verdict(2, { allowed: true })).run,
      reason: 'colony guard refuses this command (no rule named)',
    },
  ])(
    'denies the command of Bash or Monitor when the guard is $name',
    async ({ run, reason }, { expect }) => {
      const guard = colonyGuard(inColony, '/work', run);

      expect(await judge(guard, bash('ls'))).toEqual(deny(expect.stringContaining(reason)));
      expect(await judge(guard, monitor({ command: 'tail -f log' }))).toEqual(
        deny(expect.stringContaining(reason)),
      );
    },
  );
});

describe.concurrent('colonyGuard running colony', () => {
  it('runs colony from the PATH, in the folder of the agent, with its environment', async ({
    expect,
    onTestFinished,
  }) => {
    const folder = await fakeColony(
      `printf '{"allowed":false,"rule":"heavy-tool","message":"%s|%s|%s|%s"}\\n' "$(pwd -P)" "$#" "$4" "$KEEP"\nexit 2`,
      onTestFinished,
    );
    const guard = colonyGuard({ ...inColony, PATH: folder, KEEP: 'agent' }, '/nowhere');

    const answer = await judge(guard, bash('make  test', folder));
    const watched = await judge(guard, monitor({ command: 'pnpm  dev' }, folder));

    expect(answer).toEqual(deny(`${folder}|4|make  test|agent`));
    expect(watched).toEqual(deny(`${folder}|4|pnpm  dev|agent`));
  });

  it('gives no decision when colony allows', async ({ expect, onTestFinished }) => {
    const folder = await fakeColony(`echo '{"allowed":true}'`, onTestFinished);

    const answer = await judge(
      colonyGuard({ ...inColony, PATH: folder }, folder),
      bash('ls', folder),
    );

    expect(answer).toEqual({});
  });

  it('says what colony printed on its error output when it fails', async ({
    expect,
    onTestFinished,
  }) => {
    const folder = await fakeColony(
      `echo 'read the home folder: denied' >&2\nexit 4`,
      onTestFinished,
    );

    const answer = await judge(
      colonyGuard({ ...inColony, PATH: folder }, folder),
      bash('ls', folder),
    );

    expect(answer).toEqual(
      deny(
        'colony guard did not answer (it exited with code 4: read the home folder: denied): in a Colony environment, no shell command runs without its verdict',
      ),
    );
  });

  it.for([
    { name: 'is not on the PATH', script: '', executable: true, missing: true },
    { name: 'cannot be run', script: `echo '{"allowed":true}'`, executable: false, missing: false },
  ])(
    'denies the command when colony $name',
    async ({ script, executable, missing }, { expect, onTestFinished }) => {
      const folder = await fakeColony(script, onTestFinished, executable);
      const PATH = missing ? path.join(folder, 'empty') : folder;

      const answer = await judge(colonyGuard({ ...inColony, PATH }, folder), bash('ls', folder));

      expect(answer).toMatchObject(deny(expect.stringContaining('colony guard did not answer (')));
    },
  );

  it('denies the command when colony is killed by a signal', async ({ expect, onTestFinished }) => {
    const folder = await fakeColony('kill -9 $$', onTestFinished);

    const answer = await judge(
      colonyGuard({ ...inColony, PATH: folder }, folder),
      bash('ls', folder),
    );

    expect(answer).toMatchObject(
      deny(expect.stringContaining('colony guard did not answer (it was killed by SIGKILL)')),
    );
  });

  it('denies the command when colony gives no verdict in time, and kills it', async ({
    expect,
    onTestFinished,
  }) => {
    const folder = await fakeColony('exec /bin/sleep 30', onTestFinished);
    const quick: GuardExec = (file, arguments_, options) =>
      execGuard(file, arguments_, { ...options, timeout: 100 });

    const answer = await judge(
      colonyGuard({ ...inColony, PATH: folder }, folder, quick),
      bash('ls', folder),
    );

    expect(answer).toMatchObject(
      deny(
        expect.stringContaining('colony guard did not answer (it gave no verdict within 100 ms)'),
      ),
    );
  });

  it('denies a command the system cannot pass to colony', async ({ expect, onTestFinished }) => {
    const folder = await fakeColony(`echo '{"allowed":true}'`, onTestFinished);

    const answer = await judge(
      colonyGuard({ ...inColony, PATH: folder }, folder),
      bash('ls\u0000 -la', folder),
    );

    expect(answer).toMatchObject(deny(expect.stringContaining('colony guard did not answer (')));
  });
});
