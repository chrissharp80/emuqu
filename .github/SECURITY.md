# Security Policy

Emuqu is a solo-developer iOS app that handles personal HRV and sleep
data. This document covers the project's security posture, the conscious
trade-offs made for a solo workflow, and how to report a vulnerability.

## Reporting a Vulnerability

Please report suspected security vulnerabilities privately by email to
chrissharp80@gmail.com, the same address as Settings → Contact Support.

Please include:

- Affected app version / commit SHA
- Impact summary (confidentiality, integrity, availability)
- Steps to reproduce
- Any proof-of-concept details

## Response Targets (best-effort, solo maintainer)

- Initial acknowledgement: within 5 business days
- Triage update: within 14 business days
- Remediation timeline: provided after triage based on severity

Do not publicly disclose the issue until a fix is released or coordinated
disclosure is agreed.

## Data Deletion Requests (GDPR / CCPA)

The maintainer holds no copy of anyone's data and cannot delete anything on a
user's behalf; deletion runs on the user's own device against their own iCloud
container. What the app does:

1. **Settings → Advanced Data Controls → Delete All My Data.** The user types
   `DELETE MY DATA` and confirms a second time. `DataPurgeService` then:
   - closes `PurgeGate`, which refuses every archive write and skips every
     upload and full sync until the purge ends, and waits for writes already
     under way;
   - turns iCloud sync off;
   - deletes the app's CloudKit zones (`HRVSessions`, `UserSettings`) from the
     user's private database, first, through
     `CloudKitSyncManager.deleteAllRemoteData()`, but only in the iCloud
     account this device synced with (or, with none recorded, the signed-in
     one, unless sync was stopped because it is a different account): in any
     other account, or when the account cannot be checked, nothing there is
     deleted and the remote step reports failure;
   - wipes the local archive, backups, workout tracks and breadcrumbs, and
     sweeps every other file in the app's containers;
   - removes the AI provider API keys from the Keychain;
   - clears the conversation history, remembered facts and settings, and
     leaves iCloud sync off.

   It refuses to start while a recording is in progress, and if one starts
   while the iCloud copy is being deleted it stops before wiping the device.
   Another device signed into the same iCloud account turns its own sync off
   when it next finds the zones gone, keeps its local copy, and does not
   recreate them; the user runs the delete on each device.

   The trial and purchase record (`EntitlementAnchor`) is kept on purpose: a
   wipe is not a refund.

   If the remote delete fails (offline, signed out of iCloud), the local wipe
   still runs and the report says `remoteDeleted: false`, so the user can run
   it again with a connection. Signed into an iCloud account other than the
   one this device used, it deletes nothing there, and the report says so and
   tells the user to sign into that account and run it again, or to remove
   Emuqu's data from that account in its iCloud storage settings. Re-running
   is safe. The fallbacks are iCloud
   storage management on the device (Settings → [Your name] → iCloud → Manage
   Storage → Emuqu), or deleting the app from every device.
2. **Settings → Wearables → Delete Emuqu sleep from Apple Health** removes the
   sleep samples the app wrote. Deleting a session forever from the Trash (or
   its expiry there) removes everything the app wrote to Apple Health for it:
   HRV, heart rate, resting heart rate, sleep and workouts
   (`HealthWriteAndObserve.removeExports`). Otherwise, HealthKit samples the
   app wrote are removed in the Health app, from Emuqu's entry in its list of
   apps.

Data that went to a hosted AI provider, Tavily or a map, weather or elevation
service is governed by that service's own policy.

## Supported Versions

The `main` branch is the supported release line for security fixes. There is
no LTS branch.
