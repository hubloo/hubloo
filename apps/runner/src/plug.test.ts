import { create } from '@bufbuild/protobuf';
import { describe, it } from 'vitest';

import { PlugSchema } from './gen/hubloo/runner/v1/runner_pb.js';
import { plugServers, plugSettings } from './plug.js';

const remember = (event: string) => ({
  hooks: [{ type: 'command', command: `/bin/remember hook ${event}` }],
});

const ownHook = { matcher: 'Bash', hooks: [{ type: 'command' as const, command: 'audit' }] };

describe.concurrent('plugSettings', () => {
  it('keeps the settings as they are without a plug or its hooks', ({ expect }) => {
    const settings = { model: 'opus' };

    expect(plugSettings(settings)).toBe(settings);
    expect(plugSettings(settings, create(PlugSchema, { mcpServersJson: '{}' }))).toBe(settings);
    expect(plugSettings()).toBeUndefined();
  });

  it('gives the hooks of the plug alone when the user wrote no settings', ({ expect }) => {
    const hooks = { SessionStart: [remember('session-start')] };

    expect(
      plugSettings(undefined, create(PlugSchema, { hooksJson: JSON.stringify(hooks) })),
    ).toStrictEqual({ hooks });
  });

  it('lays the hooks of the plug after those of the user, both kept', ({ expect }) => {
    const settings = {
      model: 'opus',
      hooks: { PreToolUse: [ownHook], SessionStart: [ownHook] },
    };
    const plug = create(PlugSchema, {
      hooksJson: JSON.stringify({
        SessionStart: [remember('session-start')],
        Stop: [remember('turn-end')],
      }),
    });

    expect(plugSettings(settings, plug)).toStrictEqual({
      model: 'opus',
      hooks: {
        PreToolUse: [ownHook],
        SessionStart: [ownHook, remember('session-start')],
        Stop: [remember('turn-end')],
      },
    });
    expect(settings.hooks.SessionStart).toEqual([ownHook]);
  });

  it('leaves hooks of the user that Claude Code refuses as they are written', ({ expect }) => {
    const plug = create(PlugSchema, {
      hooksJson: JSON.stringify({ SessionStart: [remember('session-start')], Stop: 'all' }),
    });
    const notAnObject = { hooks: ['audit'] } as never;
    const notAList = { hooks: { SessionStart: 'audit' } } as never;

    expect(plugSettings(notAnObject, plug)).toBe(notAnObject);
    expect(plugSettings(notAList, plug)).toStrictEqual({ hooks: { SessionStart: 'audit' } });
  });

  it('refuses hooks that are not a JSON object, without quoting them', ({ expect }) => {
    for (const [hooksJson, error] of [
      ['{"SessionStart": "sk-secret', 'the hooks of the plug are not valid JSON'],
      ['["sk-secret"]', 'the hooks of the plug are not a JSON object'],
      ['null', 'the hooks of the plug are not a JSON object'],
    ] as const) {
      expect(() => plugSettings(undefined, create(PlugSchema, { hooksJson }))).toThrow(
        new Error(error),
      );
    }
  });
});

describe.concurrent('plugServers', () => {
  it('gives no server without a plug or its servers', ({ expect }) => {
    expect(plugServers()).toStrictEqual({});
    expect(plugServers(create(PlugSchema, { hooksJson: '{}' }))).toStrictEqual({});
  });

  it('gives the servers of the plug by name', ({ expect }) => {
    const servers = { remember: { type: 'stdio', command: '/bin/remember', args: ['mcp'] } };

    expect(
      plugServers(create(PlugSchema, { mcpServersJson: JSON.stringify(servers) })),
    ).toStrictEqual(servers);
  });

  it('refuses servers that are not a JSON object, without quoting them', ({ expect }) => {
    expect(() => plugServers(create(PlugSchema, { mcpServersJson: '"sk-secret"' }))).toThrow(
      new Error('the MCP servers of the plug are not a JSON object'),
    );
    expect(() => plugServers(create(PlugSchema, { mcpServersJson: '{' }))).toThrow(
      new Error('the MCP servers of the plug are not valid JSON'),
    );
  });
});
