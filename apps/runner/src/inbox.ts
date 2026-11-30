/**
 * A queue read as an async iterable: the messages of the user, pushed as they arrive and read by
 * the agent when it is ready for them.
 */
export class Inbox<T> implements AsyncIterable<T> {
  private readonly queued: T[] = [];
  private waiting: ((result: IteratorResult<T, undefined>) => void) | undefined;
  private ended = false;

  /** Adds an item; ignored once the inbox has ended. */
  push(item: T): void {
    if (this.ended) {
      return;
    }
    if (this.waiting === undefined) {
      this.queued.push(item);
      return;
    }
    const resolve = this.waiting;
    this.waiting = undefined;
    resolve({ value: item, done: false });
  }

  /** Whether the inbox has ended: its reader gets no new item. */
  get hasEnded(): boolean {
    return this.ended;
  }

  /** Ends the inbox: the reader gets the items already queued, then the end. */
  end(): void {
    this.ended = true;
    const resolve = this.waiting;
    this.waiting = undefined;
    resolve?.({ value: undefined, done: true });
  }

  [Symbol.asyncIterator](): AsyncIterator<T, undefined> {
    return {
      next: async () => {
        const item = this.queued.shift();
        if (item !== undefined) {
          return { value: item, done: false };
        }
        if (this.ended) {
          return { value: undefined, done: true };
        }
        return new Promise((resolve) => {
          this.waiting = resolve;
        });
      },
    };
  }
}
