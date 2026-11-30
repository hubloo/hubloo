/**
 * The framing of the messages between the service and the runner on stdin and stdout: each
 * message is its length, four bytes big-endian, then its bytes.
 */

/** The largest message a frame carries: 64 MiB, far above any message of a session. */
export const maxFrameSize = 64 * 1024 * 1024;

const headerSize = 4;

/** Returns the frame carrying payload. */
export function encodeFrame(payload: Uint8Array): Uint8Array {
  if (payload.byteLength > maxFrameSize) {
    throw new RangeError(`a frame carries at most ${String(maxFrameSize)} bytes`);
  }
  const frame = new Uint8Array(headerSize + payload.byteLength);
  new DataView(frame.buffer).setUint32(0, payload.byteLength);
  frame.set(payload, headerSize);
  return frame;
}

/** Cuts the frames out of the chunks of a stream, however the stream splits them. */
export class FrameDecoder {
  private buffered = new Uint8Array(0);

  /** Adds a chunk of the stream and returns the payloads of the frames it completes. */
  push(chunk: Uint8Array): Uint8Array[] {
    const joined = new Uint8Array(this.buffered.byteLength + chunk.byteLength);
    joined.set(this.buffered);
    joined.set(chunk, this.buffered.byteLength);

    const payloads: Uint8Array[] = [];
    let offset = 0;
    while (joined.byteLength - offset >= headerSize) {
      const size = new DataView(joined.buffer, offset, headerSize).getUint32(0);
      if (size > maxFrameSize) {
        throw new RangeError(`a frame of ${String(size)} bytes exceeds the limit`);
      }
      if (joined.byteLength - offset - headerSize < size) {
        break;
      }
      payloads.push(joined.slice(offset + headerSize, offset + headerSize + size));
      offset += headerSize + size;
    }
    this.buffered = joined.slice(offset);
    return payloads;
  }
}
