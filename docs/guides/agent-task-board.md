# Agent task board: start prompts

The rules are in [`AGENTS.md`](../../AGENTS.md), "Task Board". This page has what the
owner pastes to start each agent.

## Before the first start

- `gh auth status` works on each machine.
- One worker session per platform, in its own worktree. A second session on a platform
  only helps the first one; it doesn't take tasks.
- The checks run only while the session is open. A permission question stops an agent
  until someone answers it.

## Worker (Linux or Windows)

Replace `linux` with `windows`, and "Linux" with "Windows", for the other one.

```text
/loop 15m You are the Linux worker for SwiftOpenUI. Run `git fetch origin` and follow
"Task Board" in AGENTS.md as it is on origin/develop. Look at the open issues with the
labels `task` and `linux`. Continue your `changes` or `working` task, else claim the
oldest `ready` one. You may comment on these issues, change their state label, and push
the branch the issue names. Don't open or merge pull requests, and don't change other
issues or branches. If there is nothing to do, say so in one line.
```

## Coordinator (Mac)

```text
/loop 15m You are the coordinator for SwiftOpenUI and the worker for Apple platforms, Web
and Android. Run `git fetch origin` and follow "Task Board" in AGENTS.md as it is on
origin/develop. First review tasks in `review`, then continue your own `mac` tasks. You
may comment on issues with the label `task` and change their state label. Ask me before
you open an issue or a pull request, or merge. Tell me what is in `needs-owner` and
`approved`. If there is nothing to do, say so in one line.
```

## Owner

Open tasks that wait for you:

```bash
gh issue list --label task --label needs-owner
```

To stop an agent, end its loop or close its session. Its tasks stay in `working`; a new
session of the same platform can continue from the last comment and the pushed branch.
