import { describe, it } from 'vitest';

import { editsUnder } from './folders.js';

describe.concurrent('the rule of the edits under a folder', () => {
  it('names the folder from the root of the disk, spaces included', ({ expect }) => {
    expect(editsUnder('/work/app')).toBe('Edit(//work/app/**)');
    expect(editsUnder('/Users/lina/My Projects/app')).toBe('Edit(//Users/lina/My Projects/app/**)');
    expect(editsUnder('/work/a,b {c} #d !e')).toBe('Edit(//work/a,b {c} #d !e/**)');
  });

  it('gives back the characters a pattern takes for its own', ({ expect }) => {
    expect(editsUnder('/work/app [old]*')).toBe(String.raw`Edit(//work/app \[old\]\*/**)`);
  });

  it('never misses a folder whose name no pattern can write', ({ expect }) => {
    expect(editsUnder('/work/app (2024)')).toBe('Edit(//work/app ?2024?/**)');
    expect(editsUnder('/work/one) Edit(two')).toBe('Edit(//work/one? Edit?two/**)');
    expect(editsUnder(String.raw`/work/back\slash`)).toBe('Edit(//work/back?slash/**)');
    expect(editsUnder('/work/ends in a space /app ')).toBe('Edit(//work/ends in a space?/app?/**)');
  });
});
