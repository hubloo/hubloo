import { eventFrame } from './channel.js';
import type { Event } from './gen/hubloo/runner/v1/runner_pb.js';

/** The part of a writable stream the writer needs: stdout outside the tests. */
export interface FrameSink {
  write(chunk: Uint8Array, callback: (error?: Error | null) => void): boolean;
}

/**
 * Writes the events of the session to the service, in frames, and knows when they have all been
 * written: the runner must not exit with a frame still buffered, or cut in half.
 */
export class EventWriter {
  private last: Promise<void> = Promise.resolve();

  constructor(private readonly sink: FrameSink) {}

  /** Writes the frame of event; resolves once the stream has taken it. */
  async write(event: Event): Promise<void> {
    // Frames are written in order, so the last write settles after every earlier one; a write
    // that fails means the service is gone, and nothing is left to wait for.
    const written = new Promise<void>((resolve) => {
      this.sink.write(eventFrame(event), () => {
        resolve();
      });
    });
    this.last = written;
    return written;
  }

  /** Resolves once every frame written so far has been taken by the stream. */
  async drained(): Promise<void> {
    await this.last;
  }
}
