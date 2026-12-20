import { spawnSync } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { StopError, log } from "./cli.ts";
import { git } from "./git.ts";

type Manager = "pnpm" | "bun" | "npm" | "yarn";

// Order is the fallback priority when package.json does not name a package manager.
const LOCKFILES: readonly { file: string; manager: Manager }[] = [
  { file: "pnpm-lock.yaml", manager: "pnpm" },
  { file: "bun.lock", manager: "bun" },
  { file: "bun.lockb", manager: "bun" },
  { file: "package-lock.json", manager: "npm" },
  { file: "yarn.lock", manager: "yarn" },
];

export interface InstallPlan {
  command: string | null;
  source: "override" | "lockfile" | "none";
  lockfile: string | null;
  note: string | null;
}

export interface InstallResult extends InstallPlan {
  ran: boolean;
}

function declaredManager(dir: string): string | null {
  const file = join(dir, "package.json");
  if (!existsSync(file)) return null;
  try {
    const data: unknown = JSON.parse(readFileSync(file, "utf8"));
    if (data && typeof data === "object" && "packageManager" in data && typeof data.packageManager === "string") {
      return data.packageManager.split("@")[0] ?? null;
    }
  } catch {
    // A malformed package.json is the install command's problem to report.
  }
  return null;
}

function frozenCommand(manager: Manager, dir: string): string {
  switch (manager) {
    case "pnpm":
      return "pnpm install --frozen-lockfile";
    case "bun":
      return "bun install --frozen-lockfile";
    case "npm":
      return "npm ci";
    case "yarn": {
      const head = readFileSync(join(dir, "yarn.lock"), "utf8").slice(0, 500);
      return head.includes("yarn lockfile v1") ? "yarn install --frozen-lockfile" : "yarn install --immutable";
    }
  }
}

/** Picks a lockfile-frozen install command; `override` is the command from the project's AGENTS.md. */
export function planInstall(dir: string, override: string | undefined, warnings: string[]): InstallPlan {
  if (override) return { command: override, source: "override", lockfile: null, note: null };
  const present = LOCKFILES.filter((entry) => existsSync(join(dir, entry.file)));
  const first = present[0];
  if (!first) {
    const note = existsSync(join(dir, "package.json"))
      ? "有 package.json 但没有锁文件，没有安装依赖；按 AGENTS.md 的安装命令用 --install 指定。"
      : "没有 JS 锁文件，没有安装依赖；非 JS 项目按 AGENTS.md 的安装命令用 --install 指定。";
    return { command: null, source: "none", lockfile: null, note };
  }
  const declared = declaredManager(dir);
  const chosen = present.find((entry) => entry.manager === declared) ?? first;
  if (present.length > 1) {
    const files = present.map((entry) => entry.file).join("、");
    const by = chosen.manager === declared ? "package.json 的 packageManager" : "默认优先级";
    warnings.push(`同时存在多个锁文件（${files}），按${by}用了 ${chosen.file}。`);
  }
  return { command: frozenCommand(chosen.manager, dir), source: "lockfile", lockfile: chosen.file, note: null };
}

export function runInstall(dir: string, plan: InstallPlan, warnings: string[]): InstallResult {
  if (!plan.command) {
    if (plan.note) warnings.push(plan.note);
    return { ...plan, ran: false };
  }
  log(`安装依赖：${plan.command}（${dir}）`);
  // Shell form so package-manager shims (.cmd on Windows) resolve; output goes to our stderr.
  const result = spawnSync(plan.command, { cwd: dir, shell: true, stdio: ["ignore", 2, 2] });
  if (result.error) {
    throw new StopError("install-failed", `无法运行安装命令：${result.error.message}`, { command: plan.command });
  }
  if (result.status !== 0) {
    throw new StopError(
      "install-failed",
      `安装命令失败（退出码 ${result.status ?? result.signal}）。修好再继续，不要跳过安装直接跑测试。`,
      { command: plan.command, exitCode: result.status },
    );
  }
  const changed = git(dir, ["status", "--porcelain", "--", ...LOCKFILES.map((entry) => entry.file)])
    .stdout.split("\n")
    .filter((line) => line !== "");
  if (changed.length > 0) {
    throw new StopError(
      "lockfile-modified",
      "安装改写了锁文件，锁文件不许被改写。报告给用户，不要提交这个改动。",
      { command: plan.command, changed },
    );
  }
  return { ...plan, ran: true };
}
