import { create } from '@bufbuild/protobuf';
import { describe, it } from 'vitest';

import { EventSchema } from './gen/hubloo/runner/v1/runner_pb.js';
import { EventWriter, type FrameSink } from './output.js';

/** A stream that takes its chunks only when told to, as a full pipe does. */
function slowSink(): { sink: FrameSink; chunks: Uint8Array[]; flush: () => void } {
  const chunks: Uint8Array[] = [];
  const waiting: (() => void)[] = [];
  const sink: FrameSink = {
    write: (chunk, callback) => {
      chunks.push(chunk);
      waiting.push(() => {
        callback();
      });
      return false;
    },
  };
  const flush = (): void => {
    for (const done of waiting.splice(0)) {
      done();
    }
  };
  return { sink, chunks, flush };
}

const exited = create(EventSchema, { event: { case: 'exited', value: { reason: 'done' } } });

describe.concurrent('EventWriter', () => {
  it('is drained at once when nothing was written', async ({ expect }) => {
    const writer = new EventWriter(slowSink().sink);

    await expect(writer.drained()).resolves.toBeUndefined();
  });

  it('is drained only once the stream has taken every frame', async ({ expect }) => {
    const { sink, chunks, flush } = slowSink();
    const writer = new EventWriter(sink);
    let drained = false;

    void writer.write(exited);
    void writer.write(exited);
    const draining = writer.drained().then(() => {
      drained = true;
    });
    await Promise.resolve();

    expect(chunks).toHaveLength(2);
    expect(drained).toBe(false);
    flush();
    await draining;
    expect(drained).toBe(true);
  });
});
