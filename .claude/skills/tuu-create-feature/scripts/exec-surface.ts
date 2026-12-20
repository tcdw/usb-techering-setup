import { writeFileSync } from "node:fs";
import { basename, join, resolve } from "node:path";
import { parseArgs } from "node:util";
import { StopError, UsageError, parsePrNumber, runMain } from "./lib/cli.ts";
import { git, gitOut } from "./lib/git.ts";
import { resolveBase } from "./lib/remote.ts";
import { pathState, repoContext } from "./lib/repo.ts";

const USAGE = `用法：node exec-surface.ts <PR 号> [--base <分支>] [--repo <路径>]

在 review worktree（先运行 review-checkout.ts）里收集 PR 对「执行面」的改动：装依赖、
跑测试、启动 agent 时会执行或读取的文件。列出改动的文件与类别，摘出 package.json 里
改动的 scripts（标出 install 时会执行的）、新增或改动的依赖（标出非 registry 来源）、
构建放行与补丁等配置，以及锁文件里新增的非 registry 来源；除锁文件外的完整 diff 写进
patchFile。只收集，不判断：可不可疑由 agent 读完后决定。结果是 stdout 上的一个 JSON。`;

type Category =
  | "manifest"
  | "lockfile"
  | "package-manager"
  | "patches"
  | "scripts"
  | "git-hooks"
  | "ci"
  | "test-config"
  | "agent-config"
  | "agent-instructions";

const LOCKFILES = new Set(["pnpm-lock.yaml", "package-lock.json", "npm-shrinkwrap.json", "yarn.lock", "bun.lock", "bun.lockb"]);
const PACKAGE_MANAGER_FILES = new Set([
  "pnpm-workspace.yaml",
  ".npmrc",
  ".yarnrc",
  ".yarnrc.yml",
  "bunfig.toml",
  ".pnpmfile.cjs",
  ".pnpmfile.mjs",
]);
const HOOK_FILES = new Set(["lefthook.yml", "lefthook.yaml", ".lefthook.yml", ".lefthook.yaml"]);
const AGENT_DIRS = new Set([".claude", ".agents", ".codex"]);
const AGENT_INSTRUCTION_DIRS = new Set(["skills", "commands", "agents"]);

/** Paths are git paths (always `/`-separated, relative to the repo root). */
function categorize(path: string): Category | null {
  const name = basename(path);
  const [top, second] = path.split("/");
  if (name === "package.json") return "manifest";
  if (LOCKFILES.has(name)) return "lockfile";
  if (path.startsWith("patches/") || path.startsWith(".yarn/patches/")) return "patches";
  if (PACKAGE_MANAGER_FILES.has(name) || top === ".yarn") return "package-manager";
  if (top === "scripts" && second !== undefined) return "scripts";
  if (top === ".githooks" || top === ".husky" || HOOK_FILES.has(path)) return "git-hooks";
  if (top === ".github") return "ci";
  if (/^(vitest|playwright|jest)\.config\./.test(name) || /^vitest\.workspace\./.test(name)) return "test-config";
  if (top !== undefined && AGENT_DIRS.has(top)) {
    return second !== undefined && AGENT_INSTRUCTION_DIRS.has(second) ? "agent-instructions" : "agent-config";
  }
  if (top === "skills" || top === "agent-doc" || name === "AGENTS.md" || name === "CLAUDE.md") return "agent-instructions";
  return null;
}

// npm/pnpm/yarn/bun run these during `install` (prepare also runs for git dependencies).
const INSTALL_LIFECYCLE = new Set([
  "preinstall",
  "install",
  "postinstall",
  "preprepare",
  "prepare",
  "postprepare",
  "prepublish",
  "pnpm:devPreinstall",
]);
const DEPENDENCY_FIELDS = ["dependencies", "devDependencies", "optionalDependencies", "peerDependencies"];
const WATCHED_KEYS = [
  "packageManager",
  "workspaces",
  "overrides",
  "resolutions",
  "trustedDependencies",
  "patchedDependencies",
  "pnpm.overrides",
  "pnpm.onlyBuiltDependencies",
  "pnpm.neverBuiltDependencies",
  "pnpm.allowBuilds",
  "pnpm.patchedDependencies",
  "pnpm.packageExtensions",
];
const NON_REGISTRY_SPEC = /^(git\+|git:|github:|gitlab:|bitbucket:|file:|link:|portal:|https?:)/;
const NON_REGISTRY_LOCK_LINE = /(git\+|git:\/\/|github:|gitlab:|bitbucket:|codeload\.github\.com|\bfile:|http:\/\/)/;
const MAX_LOCK_MATCHES = 50;

// No external diff drivers or textconv: deterministic output, and nothing configured runs on PR content.
const DIFF_FLAGS = ["--no-color", "--no-ext-diff", "--no-textconv"];

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function stringMap(value: unknown): Record<string, string> {
  const out: Record<string, string> = {};
  if (!isRecord(value)) return out;
  for (const [key, item] of Object.entries(value)) if (typeof item === "string") out[key] = item;
  return out;
}

function valueAt(object: Record<string, unknown>, dotted: string): unknown {
  let current: unknown = object;
  for (const part of dotted.split(".")) {
    if (!isRecord(current)) return undefined;
    current = current[part];
  }
  return current;
}

function isNonRegistry(spec: string): boolean {
  const value = spec.trim();
  if (NON_REGISTRY_SPEC.test(value)) return true;
  if (/^(npm|workspace|catalog):/.test(value)) return false;
  return /^[^\s@][^\s]*\/\S+$/.test(value); // GitHub shorthand such as user/repo#ref
}

function readManifest(cwd: string, rev: string, path: string): { value: Record<string, unknown>; invalid: boolean } {
  const result = git(cwd, ["show", `${rev}:${path}`]);
  if (result.code !== 0) return { value: {}, invalid: false }; // file does not exist at this revision
  try {
    const value: unknown = JSON.parse(result.stdout);
    if (isRecord(value)) return { value, invalid: false };
  } catch {
    // reported below as invalidJson
  }
  return { value: {}, invalid: true };
}

function manifestChanges(cwd: string, mergeBase: string, path: string) {
  const before = readManifest(cwd, mergeBase, path);
  const after = readManifest(cwd, "HEAD", path);

  const scripts: { name: string; before: string | null; after: string | null; runsOnInstall: boolean }[] = [];
  const oldScripts = stringMap(before.value.scripts);
  const newScripts = stringMap(after.value.scripts);
  for (const name of new Set([...Object.keys(oldScripts), ...Object.keys(newScripts)])) {
    if (oldScripts[name] === newScripts[name]) continue;
    scripts.push({
      name,
      before: oldScripts[name] ?? null,
      after: newScripts[name] ?? null,
      runsOnInstall: INSTALL_LIFECYCLE.has(name),
    });
  }

  const dependencies: { field: string; name: string; before: string | null; after: string; nonRegistry: boolean }[] = [];
  for (const field of DEPENDENCY_FIELDS) {
    const oldDeps = stringMap(before.value[field]);
    for (const [name, spec] of Object.entries(stringMap(after.value[field]))) {
      if (oldDeps[name] === spec) continue;
      dependencies.push({ field, name, before: oldDeps[name] ?? null, after: spec, nonRegistry: isNonRegistry(spec) });
    }
  }

  const changedKeys = WATCHED_KEYS.filter(
    (key) => JSON.stringify(valueAt(before.value, key)) !== JSON.stringify(valueAt(after.value, key)),
  );
  return { path, invalidJson: before.invalid || after.invalid, scripts, dependencies, changedKeys };
}

function lockfileSources(cwd: string, mergeBase: string, paths: readonly string[], warnings: string[]) {
  const matches: { path: string; line: string }[] = [];
  let total = 0;
  for (const path of paths) {
    const diff = git(cwd, ["--literal-pathspecs", "diff", ...DIFF_FLAGS, "-U0", mergeBase, "HEAD", "--", path]).stdout;
    if (/^Binary files /m.test(diff)) {
      warnings.push(`${path} 是二进制锁文件，读不出依赖来源的变化。`);
      continue;
    }
    for (const line of diff.split("\n")) {
      if (!line.startsWith("+") || line.startsWith("+++") || !NON_REGISTRY_LOCK_LINE.test(line)) continue;
      total += 1;
      if (matches.length < MAX_LOCK_MATCHES) matches.push({ path, line: line.slice(1).trim() });
    }
  }
  return { total, matches };
}

runMain(USAGE, () => {
  const { values, positionals } = parseArgs({
    options: { base: { type: "string" }, repo: { type: "string" } },
    allowPositionals: true,
  });
  if (positionals.length !== 1) throw new UsageError("需要且只需要一个 PR 号。");
  const number = parsePrNumber(positionals[0]!);
  const repo = repoContext(values.repo ?? process.cwd());
  const reviewPath = join(repo.worktreesRoot, "review", `pr-${number}`);
  const state = pathState(reviewPath, repo.worktrees);
  if (state.kind !== "worktree" || state.worktree.prunable) {
    throw new StopError("no-review-worktree", `没有找到 review worktree ${reviewPath}：先运行 review-checkout.ts ${number}。`, {
      reviewPath,
    });
  }

  const { base } = resolveBase(repo.mainCheckout, values.base);
  const mergeBase = gitOut(
    reviewPath,
    ["merge-base", `refs/remotes/origin/${base}`, "HEAD"],
    "merge-base-failed",
    `找不到 HEAD 与 origin/${base} 的合并基点：先运行 review-checkout.ts ${number}。`,
  );
  const head = gitOut(reviewPath, ["rev-parse", "HEAD"]);
  const warnings: string[] = [];
  if (mergeBase === head) warnings.push(`PR head 已经在 origin/${base} 的历史里（多半已合并），没有可审的改动。`);

  const nameStatus = git(reviewPath, ["diff", ...DIFF_FLAGS, "--name-status", "--no-renames", "-z", mergeBase, "HEAD"]);
  if (nameStatus.code !== 0) {
    throw new StopError("git-failed", "读取 PR 改动的文件列表失败。", { stderr: nameStatus.stderr.trim() });
  }
  const fields = nameStatus.stdout.split("\0").filter((field) => field !== "");
  const files: { path: string; status: string }[] = [];
  for (let index = 0; index + 1 < fields.length; index += 2) {
    files.push({ status: fields[index]!, path: fields[index + 1]! });
  }

  const surface = files.flatMap((file) => {
    const category = categorize(file.path);
    return category ? [{ ...file, category }] : [];
  });
  const byCategory: Partial<Record<Category, string[]>> = {};
  for (const file of surface) (byCategory[file.category] ??= []).push(file.path);

  const manifests = surface.filter((file) => file.category === "manifest").map((file) => manifestChanges(reviewPath, mergeBase, file.path));
  const lockfiles = byCategory.lockfile ?? [];
  const lockSources = lockfileSources(reviewPath, mergeBase, lockfiles, warnings);

  // Lockfile diffs are often thousands of lines; they get their own command instead of the patch.
  const patchPaths = surface.filter((file) => file.category !== "lockfile").map((file) => file.path);
  let patchFile: string | null = null;
  if (patchPaths.length > 0) {
    const patch = gitOut(reviewPath, ["--literal-pathspecs", "diff", ...DIFF_FLAGS, mergeBase, "HEAD", "--", ...patchPaths]);
    patchFile = resolve(reviewPath, gitOut(reviewPath, ["rev-parse", "--git-path", "tuu-exec-surface.diff"]));
    writeFileSync(patchFile, `${patch}\n`);
  }

  return {
    pr: number,
    reviewPath,
    base,
    mergeBase,
    head,
    totalFiles: files.length,
    surface,
    byCategory,
    manifests,
    lockfileSources: lockSources,
    patchFile,
    lockfileDiffCommand:
      lockfiles.length > 0 ? `git -C "${reviewPath}" diff ${mergeBase} HEAD -- ${lockfiles.join(" ")}` : null,
    warnings,
  };
});
