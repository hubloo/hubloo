import { describe, it } from 'vitest';

import { Inbox } from './inbox.js';

async function drain(inbox: Inbox<number>): Promise<number[]> {
  const items: number[] = [];
  for await (const item of inbox) {
    items.push(item);
  }
  return items;
}

describe.concurrent('Inbox', () => {
  it('yields the queued items, then ends', async ({ expect }) => {
    const inbox = new Inbox<number>();
    for (const item of [1, 2]) {
      inbox.push(item);
    }
    inbox.end();

    expect(await drain(inbox)).toEqual([1, 2]);
  });

  it('wakes a waiting reader', async ({ expect }) => {
    const inbox = new Inbox<number>();
    const reading = drain(inbox);
    inbox.push(3);
    inbox.end();

    expect(await reading).toEqual([3]);
  });

  it('ignores what comes after the end', async ({ expect }) => {
    const inbox = new Inbox<number>();
    inbox.end();
    inbox.push(4);

    expect(await drain(inbox)).toEqual([]);
  });
});
