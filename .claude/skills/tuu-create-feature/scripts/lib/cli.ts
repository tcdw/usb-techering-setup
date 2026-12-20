// Shared CLI contract: progress goes to stderr, the result is one JSON object on stdout.
// Exit code 0 = ok, 1 = stopped (the agent reports `reason`/`message`), 2 = bad arguments.

export class StopError extends Error {
  readonly reason: string;
  readonly details: Record<string, unknown>;

  constructor(reason: string, message: string, details: Record<string, unknown> = {}) {
    super(message);
    this.name = "StopError";
    this.reason = reason;
    this.details = details;
  }
}

export class UsageError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "UsageError";
  }
}

export function log(message: string): void {
  process.stderr.write(`[tuu] ${message}\n`);
}

function emit(result: Record<string, unknown>): void {
  process.stdout.write(`${JSON.stringify(result, null, 2)}\n`);
}

function isParseArgsError(error: unknown): error is Error {
  if (!(error instanceof TypeError)) return false;
  const code = (error as { code?: unknown }).code;
  return typeof code === "string" && code.startsWith("ERR_PARSE_ARGS");
}

export function runMain(usage: string, fn: () => Record<string, unknown>): void {
  const argv = process.argv.slice(2);
  if (argv.includes("--help") || argv.includes("-h")) {
    process.stdout.write(`${usage}\n`);
    return;
  }
  try {
    emit({ ok: true, ...fn() });
  } catch (error) {
    if (error instanceof StopError) {
      emit({ ok: false, reason: error.reason, message: error.message, ...error.details });
      process.exitCode = 1;
    } else if (error instanceof UsageError || isParseArgsError(error)) {
      emit({ ok: false, reason: "usage", message: error.message, usage });
      process.exitCode = 2;
    } else {
      const message = error instanceof Error ? (error.stack ?? error.message) : String(error);
      emit({ ok: false, reason: "internal-error", message });
      process.exitCode = 1;
    }
  }
}

export function parsePrNumber(value: string): number {
  const match = /^#?(\d+)$/.exec(value.trim());
  if (!match?.[1]) throw new UsageError(`不是 PR 号：${value}`);
  return Number(match[1]);
}
