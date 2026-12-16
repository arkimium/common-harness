---
name: code-review
description: Review a change for correctness, regressions, and missing tests.
---

# Code review

Use this skill when the user asks for a review, or before declaring a risky
change finished.

1. Inspect the working tree and the relevant diff first. Do not review files
   that did not change unless they are needed to understand the change.
2. Trace each changed code path to its callers. Look for behavior changes,
   error handling gaps, broken invariants, and resource leaks.
3. Check tests that exercise the changed behavior. Run the narrowest relevant
   test command, not the whole suite.
4. Report findings by severity with `file:line` and a concrete failure case.
   If there are no findings, say so and name the checks you ran.

Do not rewrite code during a review unless the user asks for fixes.
