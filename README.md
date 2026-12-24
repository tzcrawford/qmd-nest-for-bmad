# qmd-nest-for-bmad

Start a project with its plans in one git repo and its code in another, nested inside it. One command sets up:

- **Planning with the [BMad Method](https://github.com/bmad-code-org/BMAD-METHOD) v7:** its skills, plus settings that point them at your code.
- **A git worktree for each feature:** the code repo is a bare clone, so several features can be open side by side.
- **Search over your docs with [QMD](https://github.com/tobi/qmd):** a local index of your decisions, plans and logs, updated on every commit.
- **Agent instructions:** an `AGENTS.md` that says where knowledge goes and how to work across the two repos.

```text
my-app-planning/                 planning repo: start your coding agent here
├── AGENTS.md                    rules for agents (CLAUDE.md imports it)
├── _bmad-output/                indexed by QMD
│   ├── status.md                what's happening now
│   ├── decisions.md             what was decided, and why
│   └── ...                      plans, specs and tickets from BMad
├── memory/                      dated work logs, indexed by QMD
├── _bmad/custom/workspace.md    tells BMad which repo is which
├── scripts/update_qmd.sh        reindexes the docs; a git hook runs it
└── repos/                       ignored by the planning repo
    └── my-app.git/              bare clone of the code repo
        ├── main/                worktree
        └── new-login/           worktree for a feature
```

## Why this layout

- Plans, tickets and agent notes stay out of the code repo's history and pull requests.
- An agent started in the planning repo can reach the plans and every feature branch in one session.
- Status, decisions and logs each have one place, so a new session can pick up where the last one stopped.

## Requirements

- Linux or macOS, with bash and [git](https://git-scm.com) 2.31 or newer. It's tested on Linux, including with the bash 3.2 that macOS ships, but not yet on a Mac.
- [Node.js](https://nodejs.org) 22 or newer
- [uv](https://docs.astral.sh/uv/getting-started/installation/)
- [QMD](https://github.com/tobi/qmd): `npm install -g @tobilu/qmd`. Its first indexing downloads a model of about 300 MB.
- A coding agent, such as Claude Code, Codex, Cursor or OpenCode

## Quick start

Clone this repo. Then, in the folder where you keep your projects:

```bash
path/to/qmd-nest-for-bmad/new-project.sh my-app
```

This creates `my-app-planning/` with both repos and their first commits. Nothing is pushed. The script ends by listing your next steps, such as adding remotes.

Then start your coding agent in `my-app-planning/` and say:

> hey bmad, where do I start?

### Options

| Option | What it does |
|---|---|
| `--dir DIR` | Creates the project in `DIR` instead of the current directory |
| `--code-remote URL` | Clones an existing code repo. An empty one works too |
| `--planning-remote URL` | Sets the planning repo's `origin` |
| `--agents LIST` | Coding agents that get the BMad skills, such as `claude-code,codex`. Default: `claude-code` |
| `--bmad-ref REF` | BMad Method v7 release tag or branch. Default: `v7.3.0`, the version this was tested with |

For example, to plan for a code repo you already have:

```bash
new-project.sh my-app --code-remote git@github.com:you/my-app.git --agents codex
```

## Daily use

Run these from the planning repo.

**Start a feature.** Each one gets its own branch and folder:

```bash
git -C repos/my-app.git worktree add --no-track -b new-login new-login main
```

**Build it.** Name the worktree in your request, for example: "Build story 1.2 in the `new-login` worktree". BMad commits code there, and keeps tickets and results in the planning repo.

**Search past work.** Agents do this too, because `AGENTS.md` tells them to:

```bash
qmd search "login session length" -c my-app-planning    # keywords, instant
qmd query "why did we drop passwords?" -c my-app-planning    # by meaning; first use downloads about 2 GB
```

**Clean up after a merge:**

```bash
git -C repos/my-app.git worktree remove new-login
git -C repos/my-app.git branch -d new-login
```

The generated `README.md` covers setting up the same project on another machine.

## Customizing

Everything the script writes is in [`templates/`](templates). Edit those files to change what new projects start with. Existing projects aren't affected. In file names and contents, `@@NAME@@`, `@@PLANNING@@`, `@@MAIN@@`, `@@DATE@@`, `@@BMAD_VERSION@@`, `@@CODE_REMOTE@@` and `@@PLANNING_REMOTE@@` are filled in. Files end in `.tmpl` so that git and coding agents don't treat them as this repo's own settings.

Some things you might change:

- **Pushing:** the generated `AGENTS.md` tells agents to commit, but not to push or merge unless asked.
- **What gets indexed:** `MASK` in `scripts/update_qmd.sh`.
- **BMad skills:** `_bmad/custom/`. Run `bmad-customize` in a project to change its settings with help.

## Updating BMad in a project

Projects are held at the BMad release they were created with. To move one to a newer v7 release, run this in the planning repo with the new tag and your agents:

```bash
npx bmad-method@7 install -m core-tools#v7.3.0,method#v7.3.0 -t claude-code -y
```

Then ask your agent to run `bmad setup`. If the installer said "installed, with problems", the new release has probably dropped some skills, and setup offers to remove the leftovers. Your settings in `_bmad/custom/` are kept.

## Good to know

- The post-commit hook reindexes before the commit command returns. This takes a few seconds, or longer after large changes.
- QMD keeps one index for all projects on a machine, so pass `-c <project>-planning` when you search.
- Branch names can't contain slashes, or match a folder git uses inside a bare repo, such as `hooks` or `logs`.
- The BMad installer runs with telemetry turned off.
- To delete a project, remove its folder and run `qmd collection remove <project>-planning`.

## Testing

```bash
tests/run.sh
```

This creates real projects in a temporary folder and checks them, with its own git identity and QMD index. It needs network access and takes under a minute once QMD's model is downloaded. To try another BMad release, set `BMAD_REF`, for example `BMAD_REF=main tests/run.sh`.

## License

[WTFPL](LICENSE). The BMad Method and QMD are separate projects with their own licenses, and are downloaded rather than included here.

This is an independent project. It isn't affiliated with or endorsed by BMad Code, LLC. BMad and BMad Method are trademarks of BMad Code, LLC.
