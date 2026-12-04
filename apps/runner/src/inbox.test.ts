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

describe.concurrent('Inbox.read', () => {
  it('resolves at once when the reader took every item', async ({ expect }) => {
    const inbox = new Inbox<number>();
    const iterator = inbox[Symbol.asyncIterator]();
    inbox.push(1);
    await iterator.next();

    await expect(inbox.read()).resolves.toBeUndefined();
  });

  it('waits for the reader to take the items pushed before, not those pushed after', async ({
    expect,
  }) => {
    const inbox = new Inbox<number>();
    const iterator = inbox[Symbol.asyncIterator]();
    for (const item of [1, 2]) {
      inbox.push(item);
    }
    let read = false;
    const reading = inbox.read().then(() => {
      read = true;
    });
    inbox.push(3);

    await iterator.next();
    await Promise.resolve();
    expect(read).toBe(false);
    await iterator.next();
    await reading;
    expect(read).toBe(true);
  });

  it('counts an item handed to a reader that waited for it', async ({ expect }) => {
    const inbox = new Inbox<number>();
    const iterator = inbox[Symbol.asyncIterator]();
    const next = iterator.next();
    inbox.push(1);

    expect(await next).toEqual({ value: 1, done: false });
    await expect(inbox.read()).resolves.toBeUndefined();
  });

  it('resolves once the inbox ends, whatever the reader took', async ({ expect }) => {
    const inbox = new Inbox<number>();
    inbox.push(1);
    const reading = inbox.read();
    inbox.end();

    await expect(reading).resolves.toBeUndefined();
    await expect(inbox.read()).resolves.toBeUndefined();
  });
});
