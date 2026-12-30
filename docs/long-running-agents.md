# Long-running multi-agent jobs

[Back to the README](../README.md). A procedure for a job that fans out
over many subagents and runs for hours: a full review of a codebase, a
triage of its findings, a long list of fixes. It was written after one
such job in December 2026 (a project of about 40,000 lines, 400 findings,
well over a hundred agents in three days, tested on two real devices).
Most rules came from something that went wrong in it; where the page
names no incident, the rule is practice.

The aim is a job that keeps going without its owner. So the owner is
asked once, at launch (rule 5), a choice made mid-run is written down
and not asked (rule 10), and the orchestrator never stops the whole
run to ask: single items wait for the owner, for the five reasons in
rule 12, and the rest goes on. One planned exception is compacting the orchestrator's context,
below, which in that job needed the owner's hand.

The job ran on Claude Code's Workflow tool. Rules 6, 9 and 11, and the section on compacting, depend on
its resume and wake behaviour; the rest apply to any subagent setup.
Where a rule says "in that job", it is what was seen on Claude Code
2.1.351 from 2026-12-22 to 24. The rest of what the page says of Claude
Code comes from the docs on [workflows](https://code.claude.com/docs/en/workflows)
and [model configuration](https://code.claude.com/docs/en/model-config),
read 2026-12-23, and on [permission modes](https://code.claude.com/docs/en/permission-modes),
read 2026-12-24.

Four words: a **wave** is one group of agents and the agents that check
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
   really ran on (rule 25). Pin the model id, not an alias: in that job
   the Agent tool's `opus` alias gave Opus 5.5 when 5.6 had been asked
   for. A session that has fallen back stays there until you
   run `/model`.
5. **Get the owner's answers at launch, once.** A long job fails on the
   question nobody is awake to answer. Before the first agent, ask for
   what the run will need. At the least: how many agents at once and
   what spend; which models, and what to do on a fallback; which tools
   the owner allows in advance; which private remotes it may push to
   and whether it may merge (a public push still waits, rule 12, and a
   grant in words does not answer a permission prompt, rule 9); how
   many review rounds a fix gets (rule 17 assumes one); which devices
   it may act on, how, and in which hours; whether old and new code may
   be loaded on a live system; what to do at a usage limit. Record the
   exact words. What was not granted at launch is not granted mid-run
   by silence.

## The shape of the run

6. **Waves, highest risk first, each one finished before the next
   starts.** If any agent in a wave is cut off before it reports, stop
   and resume that wave. In that job a finished wave was replayed from
   the cache and not run again.
7. **Agents write as they go.** Each saves its report to a file after
   every few findings and returns only ids, file and line, severity and
   one line. On a second launch, tell each agent that did not finish
   that its partial report exists. The orchestrator's context stays
   small, and a cut-off loses minutes.
8. **One working copy per parallel builder.** Builders that share a
   checkout overwrite each other. Each makes its own worktree and
   commits there; check its base first (the README, "Check the base of
   a subagent's worktree"). This is an exception to the guide's
   `builder`, whose file says never to commit: say so in the brief, for
   that worktree only, or have the orchestrator commit. One more agent
   joins the commits in order and runs the whole suite. A different one
   reviews the result. A job that keeps its work on a branch off `main`
   cannot use `isolation: worktree`, which starts from the remote's
   default branch: the orchestrator cuts each builder's worktree from the
   job's branch by hand (`git worktree add -b NAME
   .claude/worktrees/NAME BRANCH`) and names it in the brief (practice
   from another job, 2026-12-23 and 24).
9. **No agent does anything that can prompt.** One agent's action
   waited over six hours for an approval while the owner slept. The
   owner allows the tools the agents need before the run starts, and
   the briefs keep out what should ask. Then prove it, as rule 4 does
   for a model name. Before the launch questions of rule 5, one agent
   of each role (reader, builder, reviewer) runs each action its brief
   uses: an edit, a commit in its worktree, the test command, each
   helper script. Run it the way the job will run, from the same
   orchestration tool in the same permission mode, and read which
   actions prompted. No mode approves what a rule says to ask about: it
   prompts, or where nothing can prompt (`dontAsk` mode, `claude -p`)
   it is refused
   ([permission modes](https://code.claude.com/docs/en/permission-modes#actions-no-mode-auto-approves)).
   A workflow run pauses for an agent's prompt
   ([workflows](https://code.claude.com/docs/en/workflows)). A rule's
   pattern can match more than was meant: ours, written to guard a git
   setting, also matched a command that only read it, and that read
   waited over five minutes. What the owner granted in words at launch
   does not answer such a prompt. Either the owner changes the rule
   before launch, or the action stays the owner's and waits for them
   (rule 12). Agents commit in their own
   worktrees; the orchestrator pushes between batches, to a private
   remote. A public push still waits for the owner. With the Workflow
   tool the session is notified when a run ends; elsewhere, run one
   batch per foreground call, where there is one. On 2.1.358 a
   subagent's Agent tool in an interactive session has no
   `run_in_background` field (seen 2026-12-26): its spawn returns at
   once and the report arrives later as a message that wakes it, so an
   agent that spawns waits for every report before it hands back.
10. **Keep a ledger on disk, and let the owner set the pace.** One row
    per item: status, commit, the decision taken, what was not tried. It
    is committed after each batch. It survives a full context and a
    usage limit, and it is what the owner reviews. A choice that comes
    up mid-run goes in the ledger, not in a question: take the option
    that can be undone, or the smaller change if both can, write down
    what it was, why, and what the other was, and go on. As later items
    are built on that choice, name them in its row: the owner then sees
    what undoing it would cost. If neither can
    be undone, rule 12 applies. In that job many of the orchestrator's
    messages ended with a question to the owner; in a run with nobody
    there, each would have been a stop. A push-back on something the
    owner asked for is not such a choice: record the item with what
    breaks and the path that works, and leave it for the owner. Work in
    other areas goes on, and so does work in the same area that does
    not depend on that item. The owner says how
    many agents run at once; a change takes effect at the next batch.
11. **Change only what has not started, and count what is in flight
    first.** One stop to change models killed six agents twenty minutes
    in, against the owner's request. On a resume, the first agent whose
    prompt changed runs again, and so does every agent after it, even
    ones that had finished
    ([workflows](https://code.claude.com/docs/en/workflows#which-agents-run-again)).
    Make a new option depend on the wave, so earlier waves keep theirs.
12. **An item waits for the owner for five things only, and the
    orchestrator never stops the run to ask.** Something that cannot be undone: a public push, creating,
    changing or revealing a credential, a deletion rule 28 does not
    cover, and the like. An action on the world outside what was granted
    at launch. A safety stop (rule 25). A push-back on something the
    owner asked for (rule 10). An action the owner's permission rules
    keep for the owner (rule 9). It is the item that waits: work
    that does not depend on it goes on, and agents in flight finish. A
    permission prompt is a wait nobody chose, and it can pause the
    whole run; rule 9 is there to keep it from happening.
    Everything else is decided, recorded and continued. A refused action
    is not worked around, and the run never changes its own permissions:
    leave the item, record it, go on. A check that cannot be made takes
    with it whatever depends on it; no action is taken without the check
    that guards it (rule 20). A usage limit ends a run by itself (rule
    1); that is not a decision.

### Compacting the orchestrator mid-job

The orchestrator's context fills long before the job ends. Compact
between two of its own steps, never in the middle of one:

- **Write a resume section into the ledger first, then commit and
  push it.** What is done, what is running (the run's id and its
  items), how one batch is launched and joined, the decisions taken
  for the owner to review, any stop still open, the steps left at the
  end. Write it for a reader with
  none of the conversation: after the compaction that reader is the
  orchestrator.
- **Check that nothing in flight depends on the conversation.** In
  that job a background run did not: a batch of five builders ran
  through a compaction and its end notice woke the session as usual.
  A foreground command, or a step the orchestrator is halfway through
  by hand, does: finish it first.
- **The owner compacts.** In that job the orchestrator could not start
  a compaction itself; it said when it was safe and the owner ran
  `/compact`. If the owner is away, keep the resume section current
  after every batch, so a compaction forced by a full context loses
  nothing.
- **Afterwards, act from the files, not from the summary.** Re-read the
  ledger and the finished run's own output before the next step. In
  that job, tools the session had loaded on demand had to be loaded
  again, and files read before the compaction had to be read again
  before editing them. Keep any data file a batch script reads beside
  the ledger, not in scratch, so the resume section can point at it.

Do it early. A compaction forced by a full context can happen mid-step,
with no resume section written.

## Trusting the results

13. **Count the refutations.** Our verifiers confirmed 379 of 400
    findings, left 19 open and refuted two. So few refutations more
    likely means lenient verifiers than accurate readers. Re-read the
    top of the list against the source yourself, and run a second pass.
14. **Triage is a separate pass, with the context the readers lacked:**
    how the system is really used, and what the owner has already
    decided. Ours merged 400 findings into 249 items and found 66 that
    needed nothing.
15. **A test must fail on the old code.** Run each new test against the
    commit before the fix. Builders report it; check it.
16. **Review the fixes, every round, then stop widening.** Four review
    rounds of our fixes found real faults in them. Two late
    changes the orchestrator made itself, after the last review, were
    undone or narrowed by a further one: code written after the last review has had
    no review. Every round also returns old faults. After the final
    one, fix blockers only; the rest become rows in the list.
17. **Write down a fix's smallest form before building it, and fall back
    to it.** The smallest form is the least change that removes the
    fault as reported. Give the fix one review round, unless the owner
    set another number at launch. If the last round finds faults the fix
    itself brought in, build the smallest form, put the wider findings
    in the ledger, and move to the next item. The smallest form still
    gets its failing test (rule 15) and the whole suite before the item
    closes. A serious fault (lost data, security, control of a device)
    that the smallest form does not remove stays in the ledger as not
    fixed; it is never closed by this rule. Rule 16 is for the joined
    batch; this limit is for one fix. In that job a button label was
    wrong. The fix grew into a rework of every keyboard path in two
    dialogs, and each of two review rounds found new faults in it. The
    owner works that page with a mouse and had never used those paths.
    A change of one line closed it. The orchestrator applies this limit
    itself; the owner reads the decision in the ledger.
18. **Finish on a clean clone.** The whole suite, on a fresh clone of
    the branch, after the last commit. If CI cannot run, run its steps
    by hand and say so.

## Live hardware

19. **Ask at launch for anything that can act on the world, and record
    the owner's exact words.** One answer covers the job, for the devices
    and actions it names, under the conditions it names (rule 5).
    Permission to switch a device on is not a
    promise to stand and watch it. Our record claimed the second when
    the owner had given only the first, until it was corrected.
20. **Read the state first, hash the configuration before and after,
    and stop the devices in a `finally`.** A `finally` does not run if
    the process is killed, so give the device its own time limit too.
    Treat a restart, a reconnect
    and a config write as able to act, not only the obvious commands.
    End the job with a checklist of the state each device must be in.
    A reading has an age: in that job two devices reported safe settings
    from a value cached almost twelve hours earlier. Before each step
    that can act, take a fresh reading and show its age by the device's
    own timestamp, against a limit set before the test. If none can be
    had, skip that test. Stopping a device or making it safe never
    waits for a reading.
21. **Use a witness, and repeat.** A second device that observes the
    first is better evidence than the first device's own log. One clean
    run does not clear a fault seen once. Check your tools' clocks: a
    log query in the wrong time zone returns nothing, and nothing looks
    like a pass. Run the test on the old code first: a test that passes
    on the new code proves little until the same steps, on the same
    devices, have failed on the old. Record the measured number that
    makes the test tell the two apart (ours was the seconds between two
    commands, taken from the device's own log). Loading the old code on
    a live system is an action the launch answer must name. Where the
    old fault is dangerous to reproduce, skip the control and say so.
    If the old code passes, the test does not tell them apart.
22. **Scrub secrets by value, not by name.** A helper that hides fields
    called "code" or "key" lets the same value through inside a log
    line. Keep the values inside one helper script, never in a prompt
    or in the agent's own context. The script scans for them before
    anything is shown, saved or committed, and nothing raw from a
    device's log is printed. On a hit, redact, and tell the owner the
    value may be exposed.

## Telling the owner

23. **Give only causes you have read, and counts you have made.** A
    model change reported as "capacity" was a safety refusal in the
    log.
24. **The owner reads the last message.** Lead with what they must do
    before anything else is touched, then any correction to something
    you told them earlier, then what was proven, then what was not
    done.
25. **Keep the detail in record files, and report every safety stop.**
    Write findings and how-to detail to the record as the work is done,
    not only in chat, so a reply that is cut off does not lose the work.
    In that job safety stops cut off some replies about security
    findings, and one also switched the model. The owner was given
    a count of the stops and not what had set them off. Tell the owner
    about each stop when it happens: the category the log gives, what
    the agent was working on, what was lost, what is in the record, and
    which model is serving. Subagents hit stops too, and those show only
    in their own transcripts. The item that hit the stop waits for the
    owner, a subagent's included; other items go on.
    The record is not a way round a stop. Do not produce the stopped
    content again, reworded, split, in a file or through another agent.
    If the work is legitimate security research, the owner can apply for
    the access the docs describe
    ([model configuration](https://code.claude.com/docs/en/model-config#security-research-and-biology-workloads)).
26. **Text for someone outside gets a reader with none of the context**
    before it is sent. Ours removed labels the reader could not look
    up, and replaced each "accepted" with who accepted it. The record
    of a test gets the same reader, with the scrubbed files of rule 22
    beside it: ours
    found thirteen errors in a write-up of live tests (a miscount, a
    line left over from before the tests, claims no saved file backed)
    and none in the tests.
27. **Mark unreviewed work as unreviewed in its branch name.** Work
    outside the agreed list, set aside for the owner to take or leave,
    was pushed on its own branch and merged the same day with no review
    behind it. Keep such work local, or put its state in the branch name
    and in the first line of its commit message and pull request text.

## At the end

28. **Clean up, after checking.** Remove a worktree or branch only when
    its work is merged or pushed and its tree is clean. Then delete the
    scratch clones and one-shot scripts, and record what stayed on any
    device. Give the job one named scratch directory at the start, and
    at the end list the scratch area, not your memory of it: in that
    job the project's own test suite had left over a thousand temporary
    folders beside ours. Delete only what the job or its tests made. Keep the helpers that drive live tests
    under the job's record until the last test is done; ours were
    deleted and rebuilt three times.
