/**
 * The code of the warning the SDK emits when allowedTools approves a tool before the permission
 * callback is consulted: the runner allows the tools of the service that way on purpose.
 */
export const shadowedCallbackWarning = 'CLAUDE_SDK_CAN_USE_TOOL_SHADOWED';

/** What emits the warnings of the process: the process itself, or a fake in the tests. */
export interface WarningEmitter {
  emitWarning: (warning: string | Error, ...rest: unknown[]) => void;
}

/**
 * Drops the warnings of the given codes that target emits, and lets every other one through: a
 * warning printed on stderr would count in the logs of the service, and land in the file of
 * HUBLOO_DEBUG_RUNNER, on every start.
 */
export function dropWarnings(target: WarningEmitter, codes: readonly string[]): void {
  const emit = target.emitWarning.bind(target);
  target.emitWarning = (warning, ...rest) => {
    const [options] = rest;
    if (
      typeof options === 'object' &&
      options !== null &&
      'code' in options &&
      codes.includes(String(options.code))
    ) {
      return;
    }
    emit(warning, ...rest);
  };
}
