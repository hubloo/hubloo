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

const stoppedText = 'the session stopped';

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
    return createSdkMcpServer({
      name: serverName,
      tools: definitions.map((definition) =>
        tool(definition.name, definition.description, inputShape(definition), async (input) =>
          this.invoke(definition.name, input),
        ),
      ),
    });
  }

  /** Answers the invocation result names; ignored once answered or timed out. */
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

  private async invoke(name: string, input: Record<string, unknown>): Promise<ToolOutput> {
    if (this.stopped) {
      return output(stoppedText, true);
    }
    this.invocations += 1;
    const invocationId = `inv_${String(this.invocations)}`;
    const answer = new Promise<ToolOutput>((resolve) => {
      // The agent waits on the call: a service that never answers must not hang the session.
      const timer = setTimeout(() => {
        settle(output(`the service did not answer within ${String(this.timeout)} ms`, true));
      }, this.timeout);
      const settle = (result: ToolOutput): void => {
        this.pending.delete(invocationId);
        clearTimeout(timer);
        resolve(result);
      };
      this.pending.set(invocationId, settle);
    });
    this.emit(
      create(EventSchema, {
        event: {
          case: 'toolInvocation',
          value: { invocationId, name, inputJson: JSON.stringify(input) },
        },
      }),
    );
    return answer;
  }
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
