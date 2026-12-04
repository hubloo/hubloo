/**
 * A queue read as an async iterable: the messages of the user, pushed as they arrive and read by
 * the agent when it is ready for them.
 */
export class Inbox<T> implements AsyncIterable<T> {
  private readonly queued: T[] = [];
  private waiting: ((result: IteratorResult<T, undefined>) => void) | undefined;
  private ended = false;
  /** How many items were pushed, and how many of them the reader took. */
  private pushed = 0;
  private taken = 0;
  /** What waits for the reader to take the items pushed, by how many, in the order they came. */
  private readonly readers: { count: number; resolve: (read: boolean) => void }[] = [];

  /** Adds an item; ignored once the inbox has ended. */
  push(item: T): void {
    if (this.ended) {
      return;
    }
    this.pushed += 1;
    if (this.waiting === undefined) {
      this.queued.push(item);
      return;
    }
    const resolve = this.waiting;
    this.waiting = undefined;
    this.took();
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
    for (const reader of this.readers.splice(0)) {
      reader.resolve(true);
    }
  }

  /**
   * Resolves once the reader has taken every item pushed so far, or the inbox has ended; the items
   * pushed afterwards are not waited for.
   */
  async read(): Promise<void> {
    if (this.ended || this.taken >= this.pushed) {
      return;
    }
    const { promise, resolve } = Promise.withResolvers<boolean>();
    this.readers.push({ count: this.pushed, resolve });
    await promise;
  }

  /** Counts an item the reader took, and lets go of what waited for it. */
  private took(): void {
    this.taken += 1;
    // The readers wait for counts that only grow: those satisfied are at the head.
    while (this.readers[0] !== undefined && this.readers[0].count <= this.taken) {
      this.readers.shift()?.resolve(true);
    }
  }

  [Symbol.asyncIterator](): AsyncIterator<T, undefined> {
    return {
      next: async () => {
        const item = this.queued.shift();
        if (item !== undefined) {
          this.took();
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
