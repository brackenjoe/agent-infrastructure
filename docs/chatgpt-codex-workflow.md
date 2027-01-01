# Hand a task from ChatGPT to Codex and back

Use ChatGPT to settle a decision, Codex to change the checkout and a
fresh reader to check the result. For a small change, one person can
do the handoff and the review. Keep the brief with the work so the
next reader can see what was agreed.

## Settle the question in chat

Suppose a report omits a row when the count is zero. Should an unknown
count also print as zero? Give ChatGPT two sample rows and ask it to
find the decision that changes the answer. Ask the owner to decide.
Here the owner wants zero printed and missing counts omitted.

## Give Codex a self-contained brief

Copy the decision into the task. Include the repository and intended
revision. Substitute your paths and check command for this example.

> Work on the selected branch. Confirm the starting commit. Edit only
> report.py and tests/test_report.py. Print a row for a count of zero.
> Omit a missing count. Preserve positive counts and row order.
> Add a regression test. Run `python -m unittest discover -s tests`
> from the root before and after the fix. Show the failing case against
> the old code, the final test count and the diff. Do not publish.

Ask for the actual output if the report only says "passed". Zero tests
can explain a green result. If the old code also passes the new test,
check that the fixture reaches the affected branch.

## Give the reviewer the evidence

Use a fresh conversation or a second person. Supply the decision,
revision, diff including new files and relevant test output. Share only
material cleared for that reader. Leave the author's conclusion out.

> Review without editing. Trace zero, missing and positive counts
> through the changed code. Which case could still fail? Cite a line
> and a counterexample for each finding. Distinguish what you ran from
> what you inferred. Say which evidence you lack.

For example, a test that checks only the total cannot detect a missing
zero row. Compare the actual rows. Rerun the checks on the revision you
intend to merge. See [a real brief and report](../examples/brief-and-report.md).

## What would show that a rule holds?

| Request in the brief | Separate control to inspect | Evidence to collect |
|---|---|---|
| Edit only two files | Workspace write restrictions | In a disposable fixture, try an allowed file, a third file beside it and a file outside the allowed directory. Inspect all three. A directory restriction can leave the third file writable. |
| Keep the task offline | Environment network policy | Inspect the active policy and its logs. A failed lookup alone cannot identify the cause. |
| Run the suite before merge | Required checks on the target branch | Match the required job to the tested revision. Inspect test counts and skipped jobs. |
| Get a second review | Required approvals on the target branch | Check who reviewed which revision and what changed afterwards. |

These are checks to make in your own setup. Record the product, version,
date, settings and result. Leave untested rows open. A cooperative
response alone cannot show that a control blocked an action.

## A measured example of the distinction

On 2027-01-01, a Codex session under the contributor's account ran
Codex CLI 0.172.0-alpha.2 in a Codex Cloud task. The maintainer has
not reproduced this result. The session used a disposable Git
repository with a separate empty Codex home. Each run used
`codex debug prompt-input 'Describe the project'` at the root. The
command comes from that build's `codex debug prompt-input --help`.
The session checked for a unique sentence from the example and a
separate marker from the override in the JSON output.

| Files present | Example sentence | Override marker |
|---|---|---|
| AGENTS.md.example | absent | absent |
| Add the same text as AGENTS.md | present | absent |
| Also add AGENTS.override.md with its own marker | absent | present |

This checks which instructions reached the prompt in one CLI build.
It leaves model behaviour, cloud tasks and all four controls above
untested. See [OpenAI's discovery rules](https://developers.openai.com/codex/guides/agents-md/)
(read 2027-01-01) and the guide's [incident history](incidents.md).
