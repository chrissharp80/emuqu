# Emuqu: Keeping a Health Score Honest

**Checks that stop the number, and what we say about it, from drifting**

Technical White Paper, short edition • v2.0 • 31 December 2026

Chris Sharp

This edition says what the checks do and why. The procedures, file map and parameters are not included. Emuqu is a consumer wellness app, not a medical device.

---

## What we found

- **A recovery score goes wrong quietly.** One number changes in the code, or one word changes on a screen, and nobody reading the change notices.
- **Most of it can be caught by a machine.** Emuqu's scoring cannot change without a new version number, and every rule behind the score carries a label that says how well it is supported.
- **A check that has never failed proves nothing.** So the checks are tested too, by breaking things on purpose and making sure they notice.

## The problem

Every wearable has a readiness or recovery score. The pieces, like heart rate variability, have research behind them. The way the pieces are combined usually does not, and that includes Emuqu's.

There are two honest ways to deal with that. One is to remove every rule that has no proof, which leaves no product. The other is to keep the rules, limit them, and make it impossible to forget which ones are unproven. Emuqu does the second.

Forgetting is easy. These are the ways it happens:

- **Mixed history.** A setting is changed, and last month's scores and this month's no longer mean the same thing. They still look the same.
- **Claims that creep.** "Strong predictor" is taken out, and comes back as "strongly suggests."
- **Dead evidence.** The test that backed a rule is deleted, and the rule stays.
- **Errors that come back.** A wrong figure is corrected in one place and lives on in another.
- **Checks that cannot fail.** A check breaks, looks at nothing, and reports that all is well.
- **Moved goalposts.** A limit is raised by one so the build passes.

Each one is small and looks reasonable. A person reviewing the code reads right past it.

## What Emuqu does

**1. The scoring is locked to its version.** The build takes a fingerprint of the scoring code. If the fingerprint changes and the version does not, the build fails.

**2. Every score remembers its version.** Each saved score carries the version that made it, and the app shows it. A score from before versions were recorded says so. It is never given a version it did not have.

**3. Every rule is on a public list.** Each rule that changes a number you see is listed as validated, borrowed from research done in a different setting, or not yet validated. Each entry also says what the app may and may not say about it. [The list is here](../../Tools/science_register/register.json).

**4. Corrected claims stay corrected.** When a claim turns out to be wrong, the old wording goes on a list. If it shows up anywhere again, the build fails.

**5. The checks are checked.** Known violations are planted on purpose, and each check has to catch its own. A check that breaks has to fail, not pass.

**6. The tests are checked too.** Believable mistakes are put into the math, such as the wrong threshold or the wrong statistic. A named test has to catch each one before a release goes out.

**7. Limits only tighten.** A quality limit can get stricter on its own. Loosening one has to be written down, with a reason.

## How it was tested

This is software that checks software, so the test is whether it goes red when it should. The planted violations run in the project's automated checks, and the planted math mistakes run before a release. A planted mistake that gets skipped counts as a failure.

The full app has more than 40 of these automated checks. Nothing is merged until the required ones pass.

## What is not claimed

- None of this shows that the science is right. It shows that the numbers, the versions, the labels and the wording agree with each other and cannot change without anyone knowing.
- Whether a rule deserves its label is still a person's judgment.
- The checks look for the kinds of mistakes they were built to find. A new kind can get past them.
- One person runs this project. The checks stand in for a second reviewer. They are not the same as one.

## Dates

The full edition was first published on 8 October 2026. It compares this work with earlier tools, gives a dated record for each method, and is kept by the author.
