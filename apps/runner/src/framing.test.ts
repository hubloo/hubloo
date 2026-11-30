import { describe, it } from 'vitest';

import { encodeFrame, FrameDecoder, maxFrameSize } from './framing.js';

const bytes = (text: string): Uint8Array => new TextEncoder().encode(text);
const text = (data: Uint8Array): string => new TextDecoder().decode(data);

describe.concurrent('framing', () => {
  it('prefixes a payload with its length', ({ expect }) => {
    expect([...encodeFrame(bytes('hi'))]).toEqual([0, 0, 0, 2, 104, 105]);
  });

  it('decodes the frames of one chunk', ({ expect }) => {
    const decoder = new FrameDecoder();
    const chunk = new Uint8Array([...encodeFrame(bytes('one')), ...encodeFrame(bytes('two'))]);

    expect(decoder.push(chunk).map((payload) => text(payload))).toEqual(['one', 'two']);
  });

  it('decodes a frame split across chunks', ({ expect }) => {
    const decoder = new FrameDecoder();
    const frame = encodeFrame(bytes('split'));

    expect(decoder.push(frame.slice(0, 2))).toEqual([]);
    expect(decoder.push(frame.slice(2, 6))).toEqual([]);
    expect(decoder.push(frame.slice(6)).map((payload) => text(payload))).toEqual(['split']);
  });

  it('decodes an empty payload', ({ expect }) => {
    expect(new FrameDecoder().push(encodeFrame(new Uint8Array(0)))).toEqual([new Uint8Array(0)]);
  });

  it('refuses to encode a payload over the limit', ({ expect }) => {
    expect(() => encodeFrame(new Uint8Array(maxFrameSize + 1))).toThrow(RangeError);
  });

  it('refuses a frame announcing more than the limit', ({ expect }) => {
    const header = new Uint8Array(4);
    new DataView(header.buffer).setUint32(0, maxFrameSize + 1);

    expect(() => new FrameDecoder().push(header)).toThrow(RangeError);
  });
});
