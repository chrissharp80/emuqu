# Emuqu: Blind-Audit Convergence

**How to direct AI to a finished design**

Technical White Paper, short edition • v2.0 • 31 December 2026

Chris Sharp

This edition says how the method works and why. The prompts, the full rules and the source material are not included. Emuqu is a consumer wellness app, not a medical device.

---

## What we found

- **An AI cannot check its own design.** It is sure of itself, it reads well, and it is wrong in places it cannot see.
- **A second AI will always find something.** Fix everything it says and the design grows forever.
- **A design does finish, if reviewers are blind and settled arguments stay settled.** For Emuqu that took 40 to 50 rounds and about 200 reviews, by the author's count.
- **You know it is done by what is left.** When the complaints are about font sizes and far-fetched security problems, the real problems are gone.

## The problem

Emuqu was designed and written by AI models under one person's direction. He wrote no code by hand. This is how the design was made, and he considers it the most important part of the work.

Ask a good model to design an app and you get a long, tidy document. What is wrong with it does not show.

- **Mistakes sound like facts.** The model says a sensor cannot do something that it can.
- **It likes its own work.** Ask "is this right?" in the same conversation and it mostly agrees with itself.
- **Long conversations drift.** Requirements drop out, and ideas you rejected come back.
- **New reviewers reopen old arguments.** They do not know what was already settled.
- **Every review adds something.** Another backup, another option, another layer. Each one makes sense alone.
- **Nothing says stop.** Ask for problems and you will be given problems, every time.

## How it works

**1. One model writes, and others review.** The writer keeps the design. Every reviewer is brand new, with memory off, and sees the document and nothing else. A person owns the goal and decides when it is done.

**2. The document tells its own reviewers what to do.** It carries the design, what to check, and a list of points that are already settled, each with its reason. A reviewer who knows nothing about the past still will not reopen it.

**3. Every finding gets one question.** Does this make the product better at what it is for? If yes, it goes in. Scope creep, bloat and security for show do not.

**4. Facts are looked up.** When a reviewer and the design disagree about a fact, neither one is trusted. It gets researched, and the answer goes in the document.

**5. Every "no" is written down.** A rejected finding goes on the settled list right away. That is what lets the process end.

**6. Reviewers are not told it is round 30.** Version numbers and words like "corrected" come out. A reviewer who thinks the work is nearly done may go easy, or invent something.

**7. The last review comes from a different company's model.** Models from one family share blind spots.

**8. Then the tools, then the code.** The language and frameworks are chosen after the design is finished. The code is written to a [standing specification](../REFACTOR_SPEC.md), reviewed the same way, and everything found gets fixed.

## An example

The part of Emuqu that collects heartbeats overnight was designed this way, ending on 8 January 2026. This is how many fixes were accepted in each of the six rounds before the final version:

| Round | 1 | 2 | 3 | 4 | 5 | 6 |
|---|---:|---:|---:|---:|---:|---:|
| Fixes accepted | 7 | 17 | 9 | 6 | 1 | 3 |

The count is not what mattered. The kind of fix changed, from flaws in the system to one calculation, and then to a test and a cache. That was the sign it was done.

The first code was committed four days later. The first beta opened on 27 January 2026. By August 2026 it had 45 testers, more than 6,500 sessions and a 0.7 percent crash rate.

## What is not claimed

- This is one person's method, used on his own projects. It has not been compared with other methods in a controlled test.
- The 40 to 50 rounds and 200 reviews are the author's own count, from memory. No round-by-round log was kept.
- He developed it on his own, and he does not claim to be first. Many of the parts exist in earlier work, and the full edition credits them.
- Deciding whether a finding serves the goal is still a judgment.
- It is slow. It is worth it because a mistake found in a design costs one revision, and the same mistake found after release costs a rebuild.

## Dates

The full edition was first published on 8 October 2026. The method was first described in public on 10 August 2026, in [How I Build Production Software by Directing AI](https://chrissharp80.substack.com/p/how-i-build-production-software-by). The author's records of using it go back to February 2025. The full edition gives those records and is kept by the author.
