# Long-running multi-agent jobs

[Back to the README](../README.md). A procedure for a job that fans out
over many subagents and runs for hours: a full review of a codebase, a
triage of its findings, a long list of fixes. It was written after one
such job in December 2026 (a project of about 40,000 lines, 400 findings,
well over a hundred agents in two days, tested on two real devices).
Most rules came from something that went wrong in it; where the page
names no incident, the rule is practice.

The job ran on Claude Code's Workflow tool. Rules 5, 8 and 10, and the section on compacting, depend on
its resume and wake behaviour; the rest apply to any subagent setup.
Where a rule says "in that job", it is what was seen on Claude Code
2.1.351 on 2026-12-22 and 23. The rest of what the page says of Claude
Code comes from the docs on [workflows](https://code.claude.com/docs/en/workflows)
and [model configuration](https://code.claude.com/docs/en/model-config),
read 2026-12-23.

Three words: a **wave** is one group of agents and the agents that check
their work. A **batch** is one wave of builders, a handful of items. A
**run** is one launch of the orchestration tool. The **orchestrator**
is the session that launches runs and keeps the ledger.

## Before the first agent

1. **Read the usage limits, and say them.** "Cost is not a factor" does
   not cover a hard stop. Our first launch put 22 agents on a window
   other work had already used. Within 24 minutes the usage limit had
   stopped them all, and not one had finished. Tell the owner the limit
   state, and size the first wave so it can finish. In an interactive
   terminal on a subscription a run can pause at the limit and go on
   later; under Remote Control, `claude -p` or a background session it
   does not pause ([workflows](https://code.claude.com/docs/en/workflows#when-a-run-hits-your-usage-limit)).
2. **Pin the target.** Export one commit to a scratch directory and
   point every agent there. For a review that must be independent,
   delete the earlier reviews and working lists from the export: an
   instruction not to read them is not a barrier.
3. **Measure the baseline.** Run the test suite once on the export
   before any fan-out, and hash what the live system runs against the
   commit. A written record of what a device runs can be out of date.
4. **Settle model and effort before launch, and prove a model name with
   one agent.** On 2.1.351 a subagent set to inherit the session model
   ran on whatever model was serving the session at that moment, which
   had become a fallback. Pin the model on every agent that matters. A
   pin does not stop a safety fallback, so read which model each agent
   really ran on. A session that has fallen back stays there until you
   run `/model`.

## The shape of the run

5. **Waves, highest risk first, each one finished before the next
   starts.** If any agent in a wave is cut off before it reports, stop
   and resume that wave. In that job a finished wave was replayed from
   the cache and not run again.
6. **Agents write as they go.** Each saves its report to a file after
   every few findings and returns only ids, file and line, severity and
   one line. On a second launch, tell each agent that did not finish
   that its partial report exists. The orchestrator's context stays
   small, and a cut-off loses minutes.
7. **One working copy per parallel builder.** Builders that share a
   checkout overwrite each other. Each makes its own worktree and
   commits there; check its base first (the README, "Check the base of
   a subagent's worktree"). This is an exception to the guide's
   `builder`, whose file says never to commit: say so in the brief, for
   that worktree only, or have the orchestrator commit. One more agent
   joins the commits in order and runs the whole suite. A different one
   reviews the result.
8. **No agent does anything that can prompt.** One agent's action
   waited over six hours for an approval while the owner slept. Allow
   the tools the agents need before the run starts, and keep out of
   their briefs what should ask. Agents commit in their own worktrees;
   the orchestrator pushes between batches, to a private remote. A
   public push still waits for the owner. With the Workflow
   tool the session is notified when a run ends; elsewhere, run one
   batch per foreground call.
9. **Keep a ledger on disk, and let the owner set the pace.** One row
   per item: status, commit, the decision taken, what was not tried. It
   is committed after each batch. It survives a full context and a
   usage limit, and it is what the owner reviews. The owner says how
   many agents run at once; a change takes effect at the next batch.
10. **Change only what has not started, and count what is in flight
    first.** One stop to change models killed six agents twenty minutes
    in, against the owner's request. On a resume, the first agent whose
    prompt changed runs again, and so does every agent after it, even
    ones that had finished
    ([workflows](https://code.claude.com/docs/en/workflows#which-agents-run-again)).
    Make a new option depend on the wave, so earlier waves keep theirs.

### Compacting the orchestrator mid-job

The orchestrator's context fills long before the job ends. Compact
between two of its own steps, never in the middle of one:

- **Write a resume section into the ledger first, then commit and
  push it.** What is done, what is running (the run's id and its
  items), how one batch is launched and joined, the decisions waiting
  on the owner, the steps left at the end. Write it for a reader with
  none of the conversation: after the compaction that reader is the
  orchestrator.
- **Check that nothing in flight depends on the conversation.** In
  that job a background run did not: a batch of five builders ran
  through a compaction and its end notice woke the session as usual.
  A foreground command, or a step the orchestrator is halfway through
  by hand, does: finish it first.
- **The owner compacts.** In that job the orchestrator could not start
  a compaction itself; it said when it was safe and the owner ran
  `/compact`.
- **Afterwards, act from the files, not from the summary.** Re-read the
  ledger and the finished run's own output before the next step. In
  that job, tools the session had loaded on demand had to be loaded
  again, and files read before the compaction had to be read again
  before editing them. Keep any data file a batch script reads beside
  the ledger, not in scratch, so the resume section can point at it.

Do it early. A compaction forced by a full context can happen mid-step,
with no resume section written.

## Trusting the results

11. **Count the refutations.** Our verifiers confirmed 379 of 400
    findings, left 19 open and refuted two. So few refutations more
    likely means lenient verifiers than accurate readers. Re-read the
    top of the list against the source yourself, and run a second pass.
12. **Triage is a separate pass, with the context the readers lacked:**
    how the system is really used, and what the owner has already
    decided. Ours merged 400 findings into 249 items and found 66 that
    needed nothing.
13. **A test must fail on the old code.** Run each new test against the
    commit before the fix. Builders report it; check it.
14. **Review the fixes, every round, then stop widening.** Four review
    rounds of our fixes found real faults in them. Two late
    changes the orchestrator made itself, after the last review, were
    undone or narrowed by a further one: code written after the last review has had
    no review. Every round also returns old faults. After the final
    one, fix blockers only; the rest become rows in the list.
15. **Finish on a clean clone.** The whole suite, on a fresh clone of
    the branch, after the last commit. If CI cannot run, run its steps
    by hand and say so.

## Live hardware

16. **Ask before anything that can act on the world, and record the
    owner's exact words.** Permission to switch a device on is not a
    promise to stand and watch it. Our record claimed the second when
    the owner had given only the first, until it was corrected.
17. **Read the state first, hash the configuration before and after,
    and stop the devices in a `finally`.** A `finally` does not run if
    the process is killed, so give the device its own time limit too.
    Treat a restart, a reconnect
    and a config write as able to act, not only the obvious commands.
    End the job with a checklist of the state each device must be in.
18. **Use a witness, and repeat.** A second device that observes the
    first is better evidence than the first device's own log. One clean
    run does not clear a fault seen once. Check your tools' clocks: a
    log query in the wrong time zone returns nothing, and nothing looks
    like a pass.

## Telling the owner

19. **Give only causes you have read, and counts you have made.** A
    model change reported as "capacity" was a safety refusal in the
    log.
20. **The owner reads the last message.** Lead with what they must do
    before anything else is touched, then any correction to something
    you told them earlier, then what was proven, then what was not
    done.
21. **Keep the detail in record files, and report every safety stop.**
    Write findings and how-to detail to the record as the work is done,
    not only in chat, so a reply that is cut off does not lose the work.
    In that job safety stops cut off some replies about security
    findings, and one also switched the model. The owner was given
    a count of the stops and not what had set them off. Tell the owner
    about each stop when it happens: the category the log gives, what
    the agent was working on, what was lost, what is in the record, and
    which model is serving. Subagents hit stops too, and those show only
    in their own transcripts.
    The record is not a way round a stop. Do not produce the stopped
    content again, reworded, split, in a file or through another agent.
    If the work is legitimate security research, the owner can apply for
    the access the docs describe
    ([model configuration](https://code.claude.com/docs/en/model-config#security-research-and-biology-workloads)).
22. **Text for someone outside gets a reader with none of the context**
    before it is sent. Ours removed labels the reader could not look
    up, and replaced each "accepted" with who accepted it.

## At the end

23. **Clean up, after checking.** Remove a worktree or branch only when
    its work is merged or pushed and its tree is clean. Then delete the
    scratch clones and one-shot scripts, and record what stayed on any
    device.
