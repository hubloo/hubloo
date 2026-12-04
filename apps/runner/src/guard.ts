import { execFile, type ExecFileException } from 'node:child_process';

import type {
  HookCallback,
  HookCallbackMatcher,
  SyncHookJSONOutput,
} from '@anthropic-ai/claude-agent-sdk';

/** The variable the service sets, to the name of the environment, for a session in Colony. */
const environmentVariable = 'HUBLOO_COLONY_ENVIRONMENT';

/**
 * The tools of Claude Code whose input runs a shell command, the ones the guard judges: Bash runs
 * it once, Monitor runs it to watch what it prints.
 */
const shellTools = ['Bash', 'Monitor'];

/**
 * guardTimeout is how long colony guard is given to judge one command, in milliseconds, as long as
 * colony hooks install gives it: it answers in a few, but its first run after an install may wait
 * seconds on the system checking a new executable, and past this the command is refused rather than
 * run unjudged.
 */
export const guardTimeout = 10_000;

/** The code colony guard exits with when it refuses a command, its verdict printed all the same. */
const refusedCode = 2;

/** How many characters of what colony guard printed a denial quotes, to say why it was unread. */
const quotedLength = 300;

/**
 * GuardRun is how a run of colony guard ended: it exited with a code, having printed stdout and
 * stderr, or it gave no answer, failed saying why (it did not start, ran out of time or was killed).
 */
export type GuardRun = { code: number; stdout: string; stderr: string } | { failed: string };

/**
 * GuardExec runs a program with its arguments in the folder cwd and the environment env, for
 * timeout milliseconds at most: a child process, or a fake of it in the tests.
 */
export type GuardExec = (
  file: string,
  arguments_: string[],
  options: { cwd: string; env: Record<string, string | undefined>; timeout: number },
) => Promise<GuardRun>;

/** execGuard runs colony guard as a child process; it never rejects. */
export const execGuard: GuardExec = (file, arguments_, { cwd, env, timeout }) =>
  new Promise((resolve) => {
    try {
      execFile(
        file,
        arguments_,
        // Killed with SIGKILL, a guard that ignores SIGTERM cannot hold the command past its time.
        { cwd, env, timeout, killSignal: 'SIGKILL', encoding: 'utf8' },
        (error, stdout, stderr) => {
          resolve(ended(error, stdout, stderr, timeout));
        },
      );
    } catch (error: unknown) {
      // An argument the system cannot pass, as a command holding a NUL, throws before any start.
      resolve({ failed: errorText(error) });
    }
  });

function ended(
  error: ExecFileException | null,
  stdout: string,
  stderr: string,
  timeout: number,
): GuardRun {
  if (error === null) {
    return { code: 0, stdout, stderr };
  }
  if (typeof error.code === 'number') {
    return { code: error.code, stdout, stderr };
  }
  if (error.killed === true) {
    return { failed: `it gave no verdict within ${String(timeout)} ms` };
  }
  if (error.signal !== undefined) {
    return { failed: `it was killed by ${error.signal}` };
  }
  // A code that is a name, as ENOENT, EACCES or EPERM: colony did not start.
  return { failed: error.message };
}

/**
 * colonyGuard returns the PreToolUse hook of an agent whose environment names a Colony environment
 * in HUBLOO_COLONY_ENVIRONMENT, undefined for any other agent. Colony runs the builds, the tests,
 * the installs and the fetches of the environments of a repository, which share its clone: the
 * hook gives each command of the Bash and Monitor tools to colony guard, looked up through the PATH
 * of environment and run with it, in the folder the agent works in (folder when the agent tells
 * none), and denies a command the guard refuses with its message, which says what to run instead.
 * An allowed command, a Monitor that watches a WebSocket, or another tool, gets no decision: the
 * permissions of Claude Code apply as without the hook, since the guard redirects and never
 * approves. It fails closed, as Colony asks of a program that drives an agent: a guard that does
 * not answer, or answers no verdict, denies the command.
 */
export function colonyGuard(
  environment: Record<string, string | undefined>,
  folder: string,
  run: GuardExec = execGuard,
): HookCallbackMatcher | undefined {
  if ((environment[environmentVariable] ?? '') === '') {
    return undefined;
  }
  const judge: HookCallback = async (input) => {
    if (input.hook_event_name !== 'PreToolUse' || !shellTools.includes(input.tool_name)) {
      return {};
    }
    const toolInput = isRecord(input.tool_input) ? input.tool_input : {};
    const command = toolInput['command'];
    // A Monitor that watches a WebSocket runs no shell command.
    if (input.tool_name === 'Monitor' && command === undefined && toolInput['ws'] !== undefined) {
      return {};
    }
    if (typeof command !== 'string') {
      return deny(`the ${input.tool_name} tool gave colony guard no command to judge`);
    }
    if (command.trim() === '') {
      return {};
    }
    const cwd = input.cwd === '' ? folder : input.cwd;
    const refusal = await refusalOf(run, command, cwd, environment);
    return refusal === undefined ? {} : deny(refusal);
  };
  return { matcher: shellTools.join('|'), hooks: [judge] };
}

/** Asks colony guard about command, and returns why it may not run, undefined when it may. */
async function refusalOf(
  run: GuardExec,
  command: string,
  cwd: string,
  environment: Record<string, string | undefined>,
): Promise<string | undefined> {
  let result: GuardRun;
  try {
    // The command goes as one argument, so that colony guard reads its quotes as the shell would.
    result = await run('colony', ['guard', '--json', '--', command], {
      cwd,
      env: environment,
      timeout: guardTimeout,
    });
  } catch (error: unknown) {
    result = { failed: errorText(error) };
  }
  if ('failed' in result) {
    return unanswered(result.failed);
  }
  if (result.code !== 0 && result.code !== refusedCode) {
    const said = excerpt(result.stderr);
    return unanswered(
      `it exited with code ${String(result.code)}${said === '' ? '' : `: ${said}`}`,
    );
  }
  const verdict = verdictOf(result.stdout);
  if (verdict === undefined) {
    const printed = excerpt(result.stdout);
    return `colony guard printed no verdict (${printed === '' ? 'nothing' : printed}): in a Colony environment, no shell command runs without one`;
  }
  // An exit code that says refused while the verdict allows is no clear answer: refused too.
  if (verdict.allowed && result.code === 0) {
    return undefined;
  }
  return verdict.message === ''
    ? `colony guard refuses this command (${verdict.rule === '' ? 'no rule named' : verdict.rule})`
    : verdict.message;
}

/** Reads the JSON verdict colony guard printed: undefined when it holds no boolean allowed. */
function verdictOf(
  stdout: string,
): { allowed: boolean; rule: string; message: string } | undefined {
  let value: unknown;
  try {
    value = JSON.parse(stdout);
  } catch {
    return undefined;
  }
  if (!isRecord(value) || typeof value['allowed'] !== 'boolean') {
    return undefined;
  }
  return {
    allowed: value['allowed'],
    rule: typeof value['rule'] === 'string' ? value['rule'] : '',
    message: typeof value['message'] === 'string' ? value['message'] : '',
  };
}

function unanswered(why: string): string {
  return `colony guard did not answer (${why}): in a Colony environment, no shell command runs without its verdict`;
}

function deny(reason: string): SyncHookJSONOutput {
  return {
    hookSpecificOutput: {
      hookEventName: 'PreToolUse',
      permissionDecision: 'deny',
      permissionDecisionReason: reason,
    },
  };
}

function excerpt(text: string): string {
  return text.trim().replaceAll(/\s+/g, ' ').slice(0, quotedLength);
}

function errorText(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}
