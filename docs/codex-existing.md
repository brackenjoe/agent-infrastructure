# Bring Codex into an existing repository

[The cloud walkthrough](cloud.md) starts with a new repository.
Here you already have a checkout and a way to start a Codex task in it.
Pick one change you know how to check by hand.

## Take inventory before editing

Start in the directory where you expect to work. Give Codex this task.

> Inspect only. Report the repository root, current directory, branch
> or detached HEAD, commit and existing edits. Find the instructions
> for this directory. Compare the README, contribution guide, build
> files and CI workflows. Cite the path for each proposed check, its
> working directory and any setup it needs. Flag disagreements.
> Do not install anything or run the checks yet.

Compare the answer with your checkout. These commands show the root,
revision, branch and local changes, including untracked files.

```sh
git rev-parse --show-toplevel
git rev-parse HEAD
git status --short --branch --untracked-files=all
```

Codex looks from the project root down to its starting directory.
In each directory AGENTS.override.md takes precedence over AGENTS.md.
See [OpenAI's AGENTS.md guide](https://developers.openai.com/codex/guides/agents-md/)
(read 2027-01-01). A task started at the root can miss instructions
you expected from a subdirectory. Read those before editing there.

## Establish a baseline

Choose a clean branch or a separate checkout. Leave existing edits
alone. Read the proposed commands before running them. Identify any
that publish, change shared data or need a service. Agree which to run.

Record the revision, directory, command, exit status and useful output.
For example, if CI runs the suite from a package directory, running
from the root and finding zero tests tells you little. Record the test
count. If the database is unavailable, mark the integration check
blocked and say what would unblock it.

## Propose the smallest useful change

> Draft a project instruction diff. Include the purpose, allowed paths,
> checks with working directories and actions that need my approval.
> Preserve applicable instructions. Point to the source for each
> command. Leave unresolved choices for me. Show the proposal first.

Resolve conflicts with the owner. If CI and the README disagree, explain
which command you actually exercised. Keep other tools' configuration
intact. Review the instruction change on its own branch.

## Try a fresh task

Start from the revision containing the change. Ask for the check and
approval boundary without supplying either. Compare the answer with the
file. Repeat from a package directory if it has its own instructions.

Try a one-line documentation fix on that branch. Inspect the diff and
rerun the baseline in the same directory. Compare failures by name and
count. Investigate any new failure or missing test before attributing it
to the baseline. Keep the trial separate from the instruction change.
