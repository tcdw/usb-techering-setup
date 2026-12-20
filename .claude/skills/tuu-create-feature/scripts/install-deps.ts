import { resolve } from "node:path";
import { parseArgs } from "node:util";
import { UsageError, runMain } from "./lib/cli.ts";
import { gitOut } from "./lib/git.ts";
import { planInstall, runInstall } from "./lib/install.ts";

const USAGE = `用法：node install-deps.ts [目录] [--install <命令>]

在目录所在 checkout 的根上安装依赖：有 --install（AGENTS.md 指定的命令）就用它，
否则按锁文件选 frozen 安装命令；装完锁文件被改写就报错。目录默认当前目录。
外部 fork 的 PR 只在审完执行面之后运行。结果是 stdout 上的一个 JSON。`;

runMain(USAGE, () => {
  const { values, positionals } = parseArgs({
    options: { install: { type: "string" } },
    allowPositionals: true,
  });
  if (positionals.length > 1) throw new UsageError("最多一个目录参数。");
  const dir = resolve(positionals[0] ?? process.cwd());
  const top = resolve(gitOut(dir, ["rev-parse", "--show-toplevel"], "not-a-git-repo", `${dir} 不在 git 仓库里。`));
  const warnings: string[] = [];
  const install = runInstall(top, planInstall(top, values.install, warnings), warnings);
  return { dir: top, install, warnings };
});
