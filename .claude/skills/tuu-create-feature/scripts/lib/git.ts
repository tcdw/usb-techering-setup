import { spawnSync } from "node:child_process";
import { existsSync } from "node:fs";
import { StopError } from "./cli.ts";

export interface RunResult {
  code: number;
  stdout: string;
  stderr: string;
}

// Fail instead of hanging on a credential prompt the agent cannot answer.
const ENV = { ...process.env, GIT_TERMINAL_PROMPT: "0" };

export function run(command: string, args: readonly string[], cwd: string): RunResult {
  if (!existsSync(cwd)) {
    throw new StopError("cwd-missing", `目录不存在：${cwd}`);
  }
  const result = spawnSync(command, args, {
    cwd,
    env: ENV,
    encoding: "utf8",
    maxBuffer: 256 * 1024 * 1024,
  });
  if (result.error) {
    const code = (result.error as NodeJS.ErrnoException).code;
    if (code === "ENOENT") {
      throw new StopError("command-not-found", `找不到命令 ${command}，确认它已安装并在 PATH 里。`);
    }
    throw new StopError("command-failed", `无法运行 ${command}：${result.error.message}`);
  }
  return { code: result.status ?? 1, stdout: result.stdout, stderr: result.stderr };
}

export function git(cwd: string, args: readonly string[]): RunResult {
  return run("git", args, cwd);
}

export function gitOk(cwd: string, args: readonly string[]): boolean {
  return git(cwd, args).code === 0;
}

/** Runs git and returns trimmed stdout; any failure stops the script with `reason`. */
export function gitOut(
  cwd: string,
  args: readonly string[],
  reason = "git-failed",
  message?: string,
): string {
  const result = git(cwd, args);
  if (result.code !== 0) {
    const command = `git ${args.join(" ")}`;
    throw new StopError(reason, message ?? `${command} 失败。`, {
      command,
      cwd,
      stderr: result.stderr.trim(),
    });
  }
  return result.stdout.trim();
}

export function shortSha(sha: string): string {
  return sha.slice(0, 10);
}
