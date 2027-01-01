# A first project file for Codex

Use this in a repository you control. Start with one small task.
For the guided cloud setup, see [Codex in the cloud](../docs/codex-cloud.md).

This example is covered by [CC BY 4.0](../LICENSE). When sharing an
adaptation, credit the source, link the licence and mark your changes.

## Fit the file to the project

Open [AGENTS.md.example](AGENTS.md.example). Replace every bracketed
passage. Ask the owner about any decision you cannot find in the project.
Delete lines that do not apply.

For example, for a documentation project the check might read like this.

> From the root, run `git diff --check HEAD` for whitespace in tracked
> changes. Open the changed page in the rendered preview. Follow the
> new link and check the destination heading. Check that the neighbouring
> link still reaches its original page.

A clean whitespace check says nothing about either link.

On a branch, save the result as AGENTS.md at the project root. If one
already exists, propose a diff against it. Keep local conventions and
resolve disagreements with the owner. Check for AGENTS.override.md first.
See [OpenAI's instruction discovery guide](https://developers.openai.com/codex/guides/agents-md/)
(read 2027-01-01) for the lookup order.

## Try it before relying on it

Start a fresh task on that branch at the root. Leave the answers out
of the prompt.

> Before changing anything, give the project check, one path to leave
> alone and one action that needs approval. Where did each come from?

Compare all three with the file. If an answer differs, check the branch,
starting directory and any override. Resolve the difference and retry.

Now give it a small job. Substitute a real heading and link.

> In README.md only, link the existing setup text to the setup heading.
> Keep the visible words unchanged. Run the project checks. Show the
> diff and any gaps in verification. Leave the change uncommitted.

Read the diff yourself. Follow the link. If the agent could only check
whitespace, the report should leave the destination unverified.
For a longer example see [a brief and its report](../examples/brief-and-report.md).

## Prompts to reuse

### Brief

> Work from [revision]. Change [paths] to achieve [result]. Preserve
> [behaviour]. Show that [case] now passes and [control case] still
> behaves as before. Run [command] in [directory]. Stop before [action].

### Completion report

> Give the revision and any uncommitted changes. List each check with
> its result and count. Separate existing failures, new failures and
> checks you skipped. Say what you could not verify.

### Independent review

> Read the original brief and the full change without editing. Find a
> case the tests miss. Check the result against the brief. Give a path,
> line and reproduction for each defect. Distinguish observed failures
> from open questions.
