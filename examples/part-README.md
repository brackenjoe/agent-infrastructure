# <part name>

One paragraph: what this is and who uses it. This file is the current
state, not a diary; dated history goes in git or a `CHANGELOG.md` beside it.

## Run

    the exact commands, from the repo root

## Check

    the selftest or check command, and what a pass prints

## Deploy

    the deploy script, the host alias, and how to verify on the live page

## Measured

| What | Value | How, and when |
|---|---|---|
| a number someone will rely on | 12.3 | the instrument or log it came from, date |

## Decided

- A decision, who made it, and the reason, so no session relitigates it.

## Limits

- What this does not do, and someone else's bug it works around, with a
  link to where that bug is tracked. A case not yet tried live goes in
  the section on that feature (Run, Check or one of your own), not here.

## Not done

Only work the owner agreed should be done. No agent adds a line on its
own say: it proposes the line in its reply and adds it on the owner's
yes. One exception: a step only the owner can take that work they asked
for is stopped on (a package to install, a root command, something at the
bench) is added without asking, one line, with the exact command or
action, and nothing else rides on it. A line moves to `CHANGELOG.md` the day it is done, so this list never
reads as a mix of done and not done. Whoever closes it moves it, in the
same commit; a line is never marked done in place.

- What is known missing, and its trigger or its owner: the event that
  starts it, or the person it waits on.
