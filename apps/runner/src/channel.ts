import { fromBinary, toBinary } from '@bufbuild/protobuf';

import { encodeFrame, FrameDecoder } from './framing.js';
import {
  type Command,
  CommandSchema,
  type Event,
  EventSchema,
} from './gen/hubloo/runner/v1/runner_pb.js';

/** Reads the commands of the service from the chunks of a stream. */
export async function* readCommands(chunks: AsyncIterable<Uint8Array>): AsyncGenerator<Command> {
  const decoder = new FrameDecoder();
  for await (const chunk of chunks) {
    for (const payload of decoder.push(chunk)) {
      yield fromBinary(CommandSchema, payload);
    }
  }
}

/** Returns the frame carrying an event for the service. */
export function eventFrame(event: Event): Uint8Array {
  return encodeFrame(toBinary(EventSchema, event));
}
