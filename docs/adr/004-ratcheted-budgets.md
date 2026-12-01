# 004 — Debt is ratcheted, never waived

## Context

Every quality rule in this repository has a numeric ceiling in `.ci/*.txt`
rather than a pass/fail assertion: SwiftLint warnings, `.shared` singleton uses,
`try?` uses, legacy `ObservableObject` conformances, fixed-point fonts, test
skips. ADR 008 narrows this: a rule that holds at zero is a rule, not a
budget, and no gate measures a type's size.

That looks, at a glance, like institutionalised tolerance for debt. It is the
opposite, and the distinction matters enough to write down.

## Decision

A ceiling may only move **down**, and a floor (every `.ci/min_*.txt`, such as
the coverage minimums) only **up**. `scripts/check_budget_monotonicity.sh`
compares every numeric `.ci/*.txt` value, whole or decimal, with the baseline
and fails the build on any loosening (a ceiling raised, a floor lowered, or a
budget deleted or made non-numeric) that lacks a `budget-raise-ok:` trailer
naming the file and the reason in some commit of the compared range. The
baseline is the target branch on a pull request and the tip before the push on
a push to main, so every commit of a multi-commit push is inside the range.
A forced push leaves that tip outside the checkout; the gate fetches it by its
SHA and fails when it cannot. Only a branch-creating push, whose tip before is
the null SHA, is compared with the parent commit, and the gate says so.

No directive escapes a rule: the SwiftLint budget gate fails on any
`swiftlint:disable` in the app or watch sources. The refactor-spec gate's
per-site waivers are counted against budgets of their own so they cannot hide
inside the main number.

## Why not a hard zero

Because a rule set to an aspiration is worse than no rule. A coverage gate
that requires a figure the suite cannot reach never passes, so nobody runs it,
while the docs go on stating the figure as though it held. A gate nobody can satisfy is a gate everybody routes around,
and its documentation becomes a lie by default.

A measured ceiling is honest about the present, blocks regression immediately,
and converts "we should fix this someday" into a number that only moves one way.

## Consequence

The numbers in `.ci/` are a debt inventory, and a reviewer is right to read them
as such. That is the honest measure of what is still outstanding, which is
the point of writing it down rather than asserting a standard nobody meets.

These ceilings are debt inventories rather
than assurance targets. That is intended.
