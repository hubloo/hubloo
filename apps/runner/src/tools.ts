import {
  createSdkMcpServer,
  type McpSdkServerConfigWithInstance,
  type SdkMcpToolDefinition,
  tool,
} from '@anthropic-ai/claude-agent-sdk';
import { create } from '@bufbuild/protobuf';
import { fromJSONSchema, ZodObject, type ZodRawShape } from 'zod';

import {
  type Event,
  EventSchema,
  type ToolDefinition,
  type ToolResult,
} from './gen/hubloo/runner/v1/runner_pb.js';

/** The name of the in-process server that holds the tools of the service. */
const serverName = 'hubloo';

/** How long a call waits for the service by default, in milliseconds. */
export const defaultToolTimeout = 60_000;

/**
 * How long the agent waits on a call of the server, in milliseconds: the longest its timer holds,
 * about 24 days, so that it never cuts a call that waits for the user. The runner times the others.
 */
const serverTimeout = 2_147_483_647;

const stoppedText = 'the session stopped';

const abandonedText = 'the agent cancelled the call';

type ToolOutput = Awaited<ReturnType<SdkMcpToolDefinition['handler']>>;

/** The name the agent knows a tool of the service by, to allow it without asking. */
export function qualifiedToolName(name: string): string {
  return `mcp__${serverName}__${name}`;
}

/**
 * The tools of the service, offered to the agent as an in-process server: each call is relayed to
 * the service as a ToolInvocation and answered by the ToolResult that carries its identifier.
 */
export class AgentTools {
  private readonly pending = new Map<string, (output: ToolOutput) => void>();
  private invocations = 0;
  private stopped = false;

  constructor(
    private readonly emit: (event: Event) => void,
    private readonly timeout: number,
  ) {}

  /** Builds the server that offers the tools of definitions. */
  server(definitions: ToolDefinition[]): McpSdkServerConfigWithInstance {
    const server = createSdkMcpServer({
      name: serverName,
      tools: this.sdkTools(definitions),
      timeout: serverTimeout,
    }) as McpSdkServerConfigWithInstance & { disableAutoBackground: boolean };
    // As a message comes, the agent would move a running call to the background and carry on
    // without its result, while the call still waits for the user. The 0.3.332 typings lack the
    // option.
    server.disableAutoBackground = true;
    return server;
  }

  /** The tools of definitions as the server offers them, each relaying its calls to the service. */
  sdkTools(definitions: ToolDefinition[]): SdkMcpToolDefinition<ZodRawShape>[] {
    return definitions.map((definition) =>
      tool(definition.name, definition.description, inputShape(definition), async (input, extra) =>
        this.invoke(definition, input, abortSignal(extra)),
      ),
    );
  }

  /** Answers the invocation result names; ignored once answered, timed out or abandoned. */
  answer(result: ToolResult): void {
    this.pending.get(result.invocationId)?.(output(result.outputText, result.isError));
  }

  /**
   * Fails every call still waiting for the service, and every later one: once the session stops,
   * nothing answers them, and the agent must not wait for their timeout to end.
   */
  cancelAll(): void {
    this.stopped = true;
    for (const settle of this.pending.values()) {
      settle(output(stoppedText, true));
    }
  }

  private async invoke(
    definition: ToolDefinition,
    input: Record<string, unknown>,
    signal: AbortSignal | undefined,
  ): Promise<ToolOutput> {
    if (this.stopped) {
      return output(stoppedText, true);
    }
    this.invocations += 1;
    const invocationId = `inv_${String(this.invocations)}`;
    if (signal?.aborted === true) {
      // The agent cancelled the call before it ran: the service is told so, never asked to run it.
      this.cancelled(invocationId);
      return output(abandonedText, true);
    }
    const { promise, resolve } = Promise.withResolvers<ToolOutput>();
    // The agent waits on the call: a service that never answers must not hang the session. A call
    // that waits for the user lasts as long as the user takes.
    const timer = definition.waitsForUser
      ? undefined
      : setTimeout(() => {
          settle(output(`the service did not answer within ${String(this.timeout)} ms`, true));
        }, this.timeout);
    // The agent no longer waits for the call, as when its turn is interrupted: the service is told,
    // so that it stops waiting too, and the result it may still send is ignored.
    const abandon = (): void => {
      settle(output(abandonedText, true));
      this.cancelled(invocationId);
    };
    const settle = (result: ToolOutput): void => {
      this.pending.delete(invocationId);
      clearTimeout(timer);
      signal?.removeEventListener('abort', abandon);
      resolve(result);
    };
    this.pending.set(invocationId, settle);
    this.emit(
      create(EventSchema, {
        event: {
          case: 'toolInvocation',
          value: { invocationId, name: definition.name, inputJson: JSON.stringify(input) },
        },
      }),
    );
    signal?.addEventListener('abort', abandon, { once: true });
    return promise;
  }

  /** Tells the service that the agent no longer waits for the invocation invocationId. */
  private cancelled(invocationId: string): void {
    this.emit(create(EventSchema, { event: { case: 'toolCancelled', value: { invocationId } } }));
  }
}

/**
 * The signal the MCP server gives the handler of a call, aborted once the agent cancels the call;
 * the SDK types the argument that carries it as unknown.
 */
function abortSignal(extra: unknown): AbortSignal | undefined {
  const signal =
    typeof extra === 'object' && extra !== null && 'signal' in extra ? extra.signal : undefined;
  return signal instanceof AbortSignal ? signal : undefined;
}

/** The zod shape the SDK expects, read from the JSON schema of the definition. */
function inputShape(definition: ToolDefinition): ZodRawShape {
  const schema: unknown = JSON.parse(definition.inputSchemaJson || '{"type":"object"}');
  const parsed = fromJSONSchema(schema as Parameters<typeof fromJSONSchema>[0]);
  if (!(parsed instanceof ZodObject)) {
    throw new TypeError(`the input of the tool ${definition.name} is not an object`);
  }
  return parsed.shape;
}

function output(text: string, isError: boolean): ToolOutput {
  return { content: [{ type: 'text', text }], isError };
}
