import { describe, it } from 'vitest';

import { dropWarnings, shadowedCallbackWarning, type WarningEmitter } from './warnings.js';

function emitter(): { target: WarningEmitter; emitted: unknown[][] } {
  const emitted: unknown[][] = [];
  const target: WarningEmitter = {
    emitWarning: (...warning) => {
      emitted.push(warning);
    },
  };
  return { target, emitted };
}

describe.concurrent('dropWarnings', () => {
  it('drops the warnings of the given codes only', ({ expect }) => {
    const { target, emitted } = emitter();

    dropWarnings(target, [shadowedCallbackWarning]);
    target.emitWarning('shadowed', { code: shadowedCallbackWarning });
    target.emitWarning('deprecated', { type: 'DeprecationWarning', code: 'OTHER' });
    target.emitWarning('typed', 'ExperimentalWarning');
    target.emitWarning('bare');

    expect(emitted).toEqual([
      ['deprecated', { type: 'DeprecationWarning', code: 'OTHER' }],
      ['typed', 'ExperimentalWarning'],
      ['bare'],
    ]);
  });

  it('keeps the warnings of the process it was given', ({ expect }) => {
    const { target, emitted } = emitter();
    const original = target.emitWarning;

    dropWarnings(target, []);
    target.emitWarning('kept', { code: shadowedCallbackWarning });

    expect(target.emitWarning).not.toBe(original);
    expect(emitted).toEqual([['kept', { code: shadowedCallbackWarning }]]);
  });
});
