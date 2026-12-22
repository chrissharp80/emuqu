# Scripts

Utility scripts for the Emuqu project.

## Quality / CI scripts

### `select_simulator_destination.sh`

Selects the iPhone 17e iOS 27.2 simulator, the one the snapshot references are
recorded on, for the `Emuqu` scheme. Exits non-zero, listing the simulators it
found, when that simulator is missing.

```bash
./scripts/select_simulator_destination.sh
```

### `run_tests_with_coverage.sh`

Runs tests with code coverage enabled and evaluates the coverage gate.

Environment variables:

- `SCHEME` (default: `Emuqu`)
- `PROJECT` (default: `Emuqu.xcodeproj`)
- `RESULT_BUNDLE` (default: `build/TestResults.xcresult`)
- `MIN_COVERAGE` (optional; may only **raise** the overall floor for a run — a
  value below the committed floor is ignored. The committed floors in
  `.ci/min_coverage.txt`, `.ci/min_coverage_logic.txt` and
  `.ci/min_coverage_views.txt` are the source of truth, and a missing one is an
  error)
- `DESTINATION` (optional override, e.g. `id=<sim-id>`)
- `MAX_TEST_WORKERS` (default: `3` — above three simulator clones this machine
  loses one per run to an `xctrunner` preflight failure)

```bash
./scripts/run_tests_with_coverage.sh
```

A run that fails with a simulator-infrastructure marker in the log (a busy
host, an accessibility snapshot timeout, a missing `xctrunner`) is retried
once, but only when every failed test failed with such a marker. Any other
test failure fails the run at once.

### `check_coverage.sh`

Checks app line coverage from an `.xcresult` bundle and fails if below threshold.

```bash
./scripts/check_coverage.sh build/TestResults.xcresult
```

### `check_budget_monotonicity.sh`

Fails any diff that **loosens** a value in `.ci/*.txt` against the baseline: a
ceiling that rises, a `min_*` floor that falls, or a budget that is deleted or
no longer a number. Values may be whole or decimal (`min_coverage_views.txt` is
43.5). A file that was not a number at the baseline (`scoring_constants_hash.txt`)
is not a budget and is listed as not compared. Every debt gate is a
`count > budget` comparison, so the cheapest way to turn CI green is to edit
the number rather than pay the debt. A value with a leading zero (`08`) is a
loosening too: bash reads it as octal and the comparison errors to false. The
limits the counts are measured against are compared the same way:
`.swiftlint.yml`, the refactor spec's `MAX_BODY` / `MAX_DEPTH` and the
large-file threshold.
This is the pawl on the ratchet. A legitimate loosening needs a commit trailer:

```
budget-raise-ok: .ci/<file>.txt <why this budget legitimately grew>
```

Needs history — CI checks out with `fetch-depth: 0` for this reason.

### `check_uitest_fresh_install.sh`

Every UI-test suite must launch with `-UITests-FreshInstall`. Without it a suite
inherits the previous test's onboarding and scroll state and starts asserting
about the wrong screen. Thirteen suites were migrated onto the shared
`UITestLaunch` harness in one pass; the fourteenth was missed and turned seven
tests red against the wrong screen.

### `check_test_skip_budget.sh`

Counts skip calls (`XCTSkip`, `XCTSkipIf`, `XCTSkipUnless`, `XCTSkip.init`,
Swift Testing's `.disabled` and `withKnownIssue`; every call, comments
excluded), plus each test-plan `skippedTests` entry, disabled target and
`selectedTests` list, against `.ci/test_skip_budget.txt`; a scheme's
`SkippedTests` fails outright. A skipped test passes without asserting anything,
and a stale selector has already turned a whole class into silent skips here
once. Ratchets toward zero.

### `check_coupling_budget.sh`

Counts three kinds of coupling, each against its own budget:
hub back-references (stored properties typed as `RRCollector`,
`WorkoutRecorder`, `HealthKitManager` or `PolarManager`, directly or inside an
array or generic such as `Optional<…>`, outside the views and the four
composition-root files, `.ci/hub_back_reference_budget.txt`),
`AppDependencies.current` reads outside the composition root
(`.ci/locator_read_budget.txt`), and pass-through forwarders, a function whose
whole body calls the same-named function on another value
(`.ci/passthrough_forwarder_budget.txt`). File and function size limits pass
when code moves into another file or into a value holding the whole type;
these counts fall only when a part is given what it uses. Each ratchets toward
zero, and a count below its budget fails until the budget is lowered.

### `check_localization_bundle.sh`

Every `String(localized:)` / `NSLocalizedString` must name a bundle other than
`Bundle.main`: `LanguageManager.appBundle`, or a bundle derived from it and passed in
(`bundle: bundle`, `NarrativeLanguage.bundle`). Without it the lookup reads from `Bundle.main` and
silently ignores the in-app language picker — the string still renders, still
looks right in English, and still counts as 100% translated in the coverage
gate, because the translation exists and is simply never read. 59 calls (mostly
VoiceOver labels) were in that state.

`check_localization_coverage.sh` measures whether a translation **exists**; this
measures whether it is **reachable**.

### `check_fixed_font_budget.sh`

Counts `.system(size:)` calls with a numeric-literal size (with or without the
`Font` prefix) across the `Emuqu/` app target against
`.ci/fixed_font_budget.txt`, and those in the watch app against
`.ci/fixed_font_watch_budget.txt`. Those ignore Dynamic Type;
`View.scaledFont(size:)` is the migration target. Stands in for XCTest's
`.dynamicType` accessibility audit, which cannot see through `@ScaledMetric` and
flags correctly-scaling call sites.

### `check_strict_concurrency_enabled.sh`

Proves every build configuration is in Swift 6 language mode with
`SWIFT_STRICT_CONCURRENCY = complete`, and that warnings are errors in every
shipping configuration (Debug and Release of the app and the watch app, the
target's setting or else the project's). The
compiler is the gate for isolation hazards; this only makes sure nobody
switches it off. No build, seconds on Ubuntu (ADR 006).

### `check_thread_sanitizer.sh`

Runs the unit suite under Thread Sanitizer and fails on any race report.

`check_unchecked_sendable.sh` proves the count of concurrency escapes has not
grown. This is the only thing that can show any of them is actually correct,
because it tests them as executed rather than as annotated.

Unit suite only — the UI suite runs the app in a separate process where TSan
would have to be injected into the runner too, at prohibitive cost for a
per-PR gate. Slow enough to be its own CI job; `make ci` runs it after the
static gates. A run in which no test case executed fails: zero races from
zero tests is not a result.

### `check_xcodebuild_pinned.sh`

Fails when an `xcodebuild` invocation in the `Makefile`, a workflow, a script or
a git hook that builds, tests, archives or lists destinations lacks
`-onlyUsePackageVersionsFromResolvedFile`. Without it xcodebuild may resolve the
packages again and build against versions the committed `Package.resolved` does
not name, while the TestFlight run records that file's hash as if it were used.

The flag is defined once, as `XCODEBUILD_PINNED` in `scripts/lib/xcodebuild.sh`.
Scripts source that file and pass `"$XCODEBUILD_PINNED"`; the `Makefile` includes
it and passes `$(XCODEBUILD_PINNED)`; inline workflow steps pass the flag itself.
A variable used without the include or `source` fails too, since it would expand
to nothing. Invocations that open no project (`-version`, `-exportArchive`) are
exempt.

### `check_health_read_errors.sh`

Fails when an Apple Health read can turn a failure into an empty answer. A
HealthKit query that fails or times out is not "no workouts", "0 steps" or "no
route"; only an authorization refusal, `errorNoData` or Health missing from the
device answers a read with none (`TrainingHealthQueries.answersAsNone`).

Two rules, over `Emuqu` and the Watch app:

1. Every result handler of a HealthKit query (`HKSampleQuery`,
   `HKStatisticsQuery`, `HKAnchoredObjectQuery`, `HKWorkoutRouteQuery` and the
   other `HK…Query` types, including an `initialResultsHandler` /
   `statisticsUpdateHandler` / `updateHandler` assigned to a query) is written
   inline, and its last parameter, the error, is named and read in its body.
   `_` there, a name the body never reads, or a handler passed by name fails.
2. A `runBoundedQuery` result is never defaulted to an empty value (`?? 0`,
   `?? []`, `?? [:]`, `?? false`, `?? ""`, `?? .zero`) right after the call:
   `nil` is how it says the query timed out.

Lexical, like the other source gates: comments and string literals are blanked
first, and a result stored first and defaulted later, or a helper that returns
nil for unanswered and is then defaulted, is not seen.

```bash
./scripts/check_health_read_errors.sh            # Emuqu and the Watch app
./scripts/check_health_read_errors.sh Some/Dir   # other roots
```

### `remove_swift_file.py`

The inverse of `add_swift_file.py` — strips all four `project.pbxproj` entries
for a file (build file, file reference, group child, sources build phase).
Pass `--delete` to remove the file from disk too.

Exists because deleting a file with explicit build membership by hand is fiddly
enough that three dead protocol files were left in the tree as empty "tombstone"
comments rather than removed.

```bash
python3 scripts/remove_swift_file.py --delete Emuqu/Sources/Protocols/Dead.swift
```

### `install-git-hooks.sh`

Configures repository-local git hooks (`.githooks`).

```bash
./scripts/install-git-hooks.sh
```

## add_swift_file.py

A Python script that adds a new Swift file to the Xcode project (`Emuqu.xcodeproj`).

### Purpose

When you create a new Swift file in the project, Xcode needs to know about it. This script automates the process of adding the file to the Xcode project file (`project.pbxproj`), which involves:

1. Creating a `PBXFileReference` entry for the file
2. Creating a `PBXBuildFile` entry that references the file
3. Adding the file to the appropriate `PBXGroup` (folder in Xcode)
4. Adding the build file to the `PBXSourcesBuildPhase` so it gets compiled

### Usage

```bash
python3 scripts/add_swift_file.py <relative_path_to_swift_file>
```

### Example

```bash
# Add a new file to the Collection folder
python3 scripts/add_swift_file.py Emuqu/Sources/Collection/RRRecoveryEngine.swift

# Add a new file to the Models folder
python3 scripts/add_swift_file.py Emuqu/Sources/Models/RecoveryMetrics.swift

# Add a new file to the Views folder
python3 scripts/add_swift_file.py Emuqu/Sources/Views/RecoveryView.swift
```

### Supported Folders

The script recognizes the following folder paths:

- `Emuqu/Sources/Models`
- `Emuqu/Sources/Analysis`, `Emuqu/Sources/Analysis/CauseDetection`
- `Emuqu/Sources/Collection`
- `Emuqu/Sources/Storage`
- `Emuqu/Sources/Export`
- `Emuqu/Sources/Views`, `Emuqu/Sources/Views/Onboarding`,
  `Emuqu/Sources/Views/Record`, `Emuqu/Sources/Views/Results`
- `Emuqu/Sources/Import`
- `Emuqu/Sources/Protocols`
- `Emuqu/Sources/Services`
- `Emuqu/Sources/ViewModels`
- `Emuqu/Sources/Utilities`
- `Emuqu/Sources/Assistant` and its `Chat`, `Context`, `Facts`, `Keys`,
  `Providers`, `ViewModel` and `Views` subfolders
- `EmuquTests`, `EmuquTests/Helpers`, `EmuquTests/Mocks`

### How It Works

1. **ID Generation**: The script generates unique hexadecimal IDs that don't collide with existing IDs in the project. IDs follow Xcode's format (e.g., `A1100047001`).

2. **File Reference**: Creates a `PBXFileReference` entry that tells Xcode about the new Swift file.

3. **Build File**: Creates a `PBXBuildFile` entry that references the file and marks it for compilation.

4. **Group Assignment**: Adds the file to the appropriate `PBXGroup` based on its folder path, so it appears in the correct location in Xcode's file navigator.

5. **Build Phase**: Adds the file to the `PBXSourcesBuildPhase` so it gets compiled when you build the app.

### Notes

- The file doesn't need to exist yet when you run the script - the script will add it to the project, and you can create the file afterward.
- The script validates that the path ends with `.swift`.
- After running the script, open Xcode to verify the changes. The file should appear in the appropriate folder in the Project Navigator.
- If you get an error about not finding a group, make sure your file path matches one of the supported folders listed above.

### Troubleshooting

**Error: "Could not find group for path"**
- Make sure your file path starts with `Emuqu/Sources/` and uses one of the supported folder names.
- Check that the folder name is spelled correctly and matches exactly.

**Error: "Could not find project file"**
- Make sure you're running the script from the project root directory or using the correct path.

**File doesn't appear in Xcode after running the script**
- Try closing and reopening Xcode.
- Check that the script completed successfully with no errors.
- Verify that the `project.pbxproj` file was modified (check the file's modification timestamp).

### Safety

The script:
- Only modifies the `project.pbxproj` file
- Generates unique IDs to avoid collisions
- Does not delete or modify existing entries
- Can be safely re-run if something goes wrong (though you may want to revert the pbxproj file first)

It's recommended to commit your changes before running the script so you can easily revert if needed.
