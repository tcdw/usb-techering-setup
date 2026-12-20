import { StopError, log } from "./cli.ts";
import { git, gitOut } from "./git.ts";

export interface RemoteHeads {
  defaultBranch: string | null;
  /** Full ref name → sha, only for the refs that were asked for. */
  heads: Map<string, string>;
}

export function probeRemote(cwd: string, refs: readonly string[]): RemoteHeads {
  const result = git(cwd, ["ls-remote", "--symref", "origin", "HEAD", ...refs]);
  if (result.code !== 0) {
    throw new StopError(
      "remote-unreachable",
      "读不到远端 origin（网络、鉴权或 remote 配置问题）。流程中止，不要改用本地分支。",
      { stderr: result.stderr.trim() },
    );
  }
  let defaultBranch: string | null = null;
  const heads = new Map<string, string>();
  for (const line of result.stdout.split("\n")) {
    const symref = /^ref: refs\/heads\/(.+)\tHEAD$/.exec(line);
    if (symref?.[1]) {
      defaultBranch = symref[1];
      continue;
    }
    const [sha, ref] = line.split("\t");
    // ls-remote patterns match ref name tails, so keep exact matches only.
    if (sha && ref && refs.includes(ref)) heads.set(ref, sha);
  }
  return { defaultBranch, heads };
}

export type BaseSource = "override" | "develop" | "remote-default";

export interface BaseInfo {
  base: string;
  source: BaseSource;
  remote: RemoteHeads;
}

/**
 * Integration branch: `--base` (from the project's AGENTS.md) when given; otherwise
 * `develop` if the remote has it; otherwise the remote default branch.
 */
export function resolveBase(cwd: string, override: string | undefined, extraRefs: readonly string[] = []): BaseInfo {
  log("探测集成分支…");
  const wanted = override ? `refs/heads/${override}` : "refs/heads/develop";
  const remote = probeRemote(cwd, [wanted, ...extraRefs]);
  if (override) {
    if (!remote.heads.has(wanted)) {
      throw new StopError(
        "base-not-on-remote",
        `远端没有分支 ${override}（来自 --base）。核对 AGENTS.md 写的集成分支。`,
        { base: override },
      );
    }
    return { base: override, source: "override", remote };
  }
  if (remote.heads.has(wanted)) return { base: "develop", source: "develop", remote };
  if (remote.defaultBranch) return { base: remote.defaultBranch, source: "remote-default", remote };
  throw new StopError(
    "base-undetected",
    "远端既没有 develop，也读不到默认分支。流程中止；问用户集成分支是哪个，再用 --base 传入。",
  );
}

export function baseRefspec(base: string): string {
  return `+refs/heads/${base}:refs/remotes/origin/${base}`;
}

export function fetchFromOrigin(cwd: string, refspecs: readonly string[], what: string): void {
  log(`git fetch ${what}…`);
  gitOut(
    cwd,
    ["fetch", "--no-tags", "origin", ...refspecs],
    "fetch-failed",
    `git fetch ${what} 失败。流程中止，不要改用本地分支继续。`,
  );
}
