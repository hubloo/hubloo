import type { McpServerConfig, Settings } from '@anthropic-ai/claude-agent-sdk';

import type { Plug } from './gen/hubloo/runner/v1/runner_pb.js';

/**
 * Reads one JSON object of a plug. The errors never quote it: a command or a variable of a server
 * may hold a secret.
 */
function plugObject(json: string, what: string): Record<string, unknown> {
  let value: unknown;
  try {
    value = JSON.parse(json);
  } catch {
    throw new Error(`the ${what} of the plug are not valid JSON`);
  }
  if (!isRecord(value)) {
    throw new Error(`the ${what} of the plug are not a JSON object`);
  }
  return value;
}

/**
 * plugSettings returns the settings an agent is given: those of the user, with the hooks of the plug
 * laid in after their own at each event, so that both run; undefined when there are neither. A
 * hooks value of the user that is not an object, or an event of theirs that is not a list, is left
 * as written, the hooks of the plug at that place dropped: Claude Code refuses those settings
 * whatever the plug adds, as without one.
 */
export function plugSettings(settings?: Settings, plug?: Plug): Settings | undefined {
  if (plug === undefined || plug.hooksJson === '') {
    return settings;
  }
  const hooks = plugObject(plug.hooksJson, 'hooks');
  const written: unknown = settings?.hooks ?? {};
  if (!isRecord(written)) {
    return settings;
  }
  const merged: Record<string, unknown> = { ...written };
  for (const [event, matchers] of Object.entries(hooks)) {
    const own: unknown = written[event] ?? [];
    if (Array.isArray(own) && Array.isArray(matchers)) {
      merged[event] = [...(own as unknown[]), ...(matchers as unknown[])];
    }
  }
  return { ...settings, hooks: merged as NonNullable<Settings['hooks']> };
}

/** plugServers returns the MCP servers of the plug by name, none without a plug. */
export function plugServers(plug?: Plug): Record<string, McpServerConfig> {
  if (plug === undefined || plug.mcpServersJson === '') {
    return {};
  }
  return plugObject(plug.mcpServersJson, 'MCP servers') as Record<string, McpServerConfig>;
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}
