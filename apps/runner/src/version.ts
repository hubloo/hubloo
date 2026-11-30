/** The version of the runner, set when the build compiles it (--define). */
export const runnerVersion = process.env['HUBLOO_RUNNER_VERSION'] ?? 'dev';

/**
 * The version of Claude Code the SDK of the runner was built and tested with, read from the SDK
 * when the build compiles the runner (--define).
 */
export const claudeCodeVersion = process.env['HUBLOO_CLAUDE_CODE_VERSION'] ?? 'unknown';
