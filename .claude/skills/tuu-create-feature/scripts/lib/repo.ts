import { existsSync, readdirSync, realpathSync, statSync } from "node:fs";
import { basename, dirname, join, resolve } from "node:path";
import { StopError } from "./cli.ts";
import { git, gitOk } from "./git.ts";

export interface Worktree {
  path: string;
  head: string | null;
  /** Full ref name, e.g. refs/heads/feature/foo; null when detached. */
  branch: string | null;
  detached: boolean;
  bare: boolean;
  /** Registered, but its directory no longer exists. */
  prunable: boolean;
}

export interface RepoContext {
  /** The main checkout: `$REPO` in the skill docs. */
  mainCheckout: string;
  /** Folder name of the main checkout: `$NAME`. */
  name: string;
  /** `../$NAME.worktrees`, next to the main checkout. */
  worktreesRoot: string;
  worktrees: Worktree[];
}

export function listWorktrees(cwd: string): Worktree[] {
  const result = git(cwd, ["worktree", "list", "--porcelain", "-z"]);
  if (result.code !== 0) {
    throw new StopError("git-failed", "git worktree list 失败。", { stderr: result.stderr.trim() });
  }
  const entries: Worktree[] = [];
  let current: Worktree | null = null;
  for (const field of result.stdout.split("\0")) {
    if (field === "") {
      if (current) entries.push(current);
      current = null;
      continue;
    }
    const space = field.indexOf(" ");
    const key = space === -1 ? field : field.slice(0, space);
    const value = space === -1 ? "" : field.slice(space + 1);
    if (key === "worktree") {
      if (current) entries.push(current);
      current = { path: value, head: null, branch: null, detached: false, bare: false, prunable: false };
      continue;
    }
    if (!current) continue;
    if (key === "HEAD") current.head = value;
    else if (key === "branch") current.branch = value;
    else if (key === "detached") current.detached = true;
    else if (key === "bare") current.bare = true;
    else if (key === "prunable") current.prunable = true;
  }
  if (current) entries.push(current);
  return entries;
}

export function repoContext(cwd: string): RepoContext {
  const dir = resolve(cwd);
  if (!existsSync(dir)) {
    throw new StopError("not-a-git-repo", `目录不存在：${dir}`);
  }
  const top = git(dir, ["rev-parse", "--show-toplevel"]);
  if (top.code !== 0) {
    throw new StopError("not-a-git-repo", `${dir} 不在 git 仓库里。`, { stderr: top.stderr.trim() });
  }
  const worktrees = listWorktrees(dir);
  const main = worktrees[0];
  if (!main || main.bare) {
    throw new StopError(
      "unsupported-repo",
      "主仓库是 bare 仓库；本流程只支持「主 checkout 旁边挂 worktree」的布局。",
    );
  }
  const mainCheckout = resolve(main.path);
  const name = basename(mainCheckout);
  return { mainCheckout, name, worktreesRoot: join(dirname(mainCheckout), `${name}.worktrees`), worktrees };
}

/** Resolves symlinks of the longest existing ancestor so /tmp and /private/tmp compare equal. */
function canonical(path: string): string {
  let current = resolve(path);
  const rest: string[] = [];
  for (;;) {
    try {
      return join(realpathSync.native(current), ...rest);
    } catch {
      const parent = dirname(current);
      if (parent === current) return resolve(path);
      rest.unshift(basename(current));
      current = parent;
    }
  }
}

export function samePath(a: string, b: string): boolean {
  const left = canonical(a);
  const right = canonical(b);
  if (process.platform === "win32" || process.platform === "darwin") {
    return left.toLowerCase() === right.toLowerCase();
  }
  return left === right;
}

export type PathState =
  | { kind: "missing" }
  | { kind: "empty-dir" }
  | { kind: "occupied" }
  | { kind: "worktree"; worktree: Worktree };

export function pathState(path: string, worktrees: readonly Worktree[]): PathState {
  const worktree = worktrees.find((entry) => samePath(entry.path, path));
  if (worktree) return { kind: "worktree", worktree };
  if (!existsSync(path)) return { kind: "missing" };
  if (statSync(path).isDirectory() && readdirSync(path).length === 0) return { kind: "empty-dir" };
  return { kind: "occupied" };
}

/** `git status --porcelain` lines; empty means clean. */
export function statusLines(dir: string): string[] {
  const result = git(dir, ["status", "--porcelain"]);
  if (result.code !== 0) {
    throw new StopError("git-failed", `无法读取 ${dir} 的 git status。`, { stderr: result.stderr.trim() });
  }
  return result.stdout.split("\n").filter((line) => line !== "");
}

export function refExists(cwd: string, ref: string): boolean {
  return gitOk(cwd, ["show-ref", "--verify", "--quiet", ref]);
}

export function describeWorktree(worktree: Worktree): string {
  if (worktree.branch) return `签出了 ${worktree.branch.replace(/^refs\/heads\//, "")}`;
  if (worktree.detached) return `detached 在 ${worktree.head?.slice(0, 10) ?? "未知提交"}`;
  return "状态未知";
}
