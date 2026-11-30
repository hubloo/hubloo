import { create, fromBinary, toBinary } from '@bufbuild/protobuf';
import { describe, it } from 'vitest';

import { eventFrame, readCommands } from './channel.js';
import { encodeFrame } from './framing.js';
import { CommandSchema, EventSchema } from './gen/hubloo/runner/v1/runner_pb.js';

async function* chunks(...parts: Uint8Array[]): AsyncGenerator<Uint8Array> {
  for (const part of parts) {
    await Promise.resolve();
    yield part;
  }
}

describe.concurrent('channel', () => {
  it('reads the commands of frames split across chunks', async ({ expect }) => {
    const frame = encodeFrame(
      toBinary(
        CommandSchema,
        create(CommandSchema, { command: { case: 'send', value: { id: 'm1', text: 'hi' } } }),
      ),
    );
    const commands = [];
    for await (const command of readCommands(chunks(frame.slice(0, 3), frame.slice(3)))) {
      commands.push(command);
    }

    expect(commands).toHaveLength(1);
    expect(commands[0]?.command).toMatchObject({ case: 'send', value: { id: 'm1', text: 'hi' } });
  });

  it('frames an event', ({ expect }) => {
    const event = create(EventSchema, { event: { case: 'exited', value: { reason: 'done' } } });
    const frame = eventFrame(event);

    expect(fromBinary(EventSchema, frame.slice(4)).event).toMatchObject({
      case: 'exited',
      value: { reason: 'done' },
    });
  });
});
