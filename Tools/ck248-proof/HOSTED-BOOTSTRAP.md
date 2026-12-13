# CK-248 / one manual hosted proof slot

**Published manual QA ref. Dispatch once only after exact-head standard CI is green and CK-244 priority permits.**
This QA-only branch is `codex/ck-248-hosted-proof`. Product source is pinned to
`72784fe9b8ddfc9deacc75e9bb1cd1d908bf938a`; this QA commit is not a product PR and
must never be merged to main. Opening a PR from it is unnecessary and can trigger
other repository PR workflows. The product/implementation branch keeps its normal CI.

## Why the QA branch overrides `ci.yml`

[GitHub requires a manually triggered workflow file to exist on the default branch](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/manually-run-a-workflow).
Jimmy already has an enabled `workflow_dispatch` at `.github/workflows/ci.yml` on main.
A new workflow filename confined to the QA branch would not bootstrap manual dispatch.
The existing default-branch CI does not collect this native clip, so the QA branch alone
overrides the existing path with a manual-only wrapper. There are no required dispatch
inputs; the product SHA is fixed in that QA YAML. Neither the base path nor main is edited.

Once authorized, verify there is no active CK-248 proof, CK-244 no longer needs priority,
the remote QA ref matches the prepared commit, and the product pin is still the intended
candidate. Then run **once**:

```sh
gh workflow run ci.yml --repo chenkahana/Jimmy --ref codex/ck-248-hosted-proof
```

Never omit the ref (that would run ordinary CI on the default branch). Never run this as a
PR workflow or the TestFlight workflow. Access to write the QA workflow ref and manually
dispatch Actions, Xcode 27/iOS 27 iPhone availability on the `xcode-27` hosted label, and
enabled Actions are prerequisites. Package resolution for pinned GRDB and an optional
Homebrew XcodeGen install require normal hosted runner access. No signing secrets are
required: the runner uses the existing repository config, simulator destination, and
both signing-off switches. It uses per-process `DEVELOPER_DIR`; it neither selects global
Xcode nor touches an installed personal app. If no toolchain/device is present or if the
XCTest fixture does not compile or run, the result is a failure, not evidence.

## What to verify

- `dispatch.txt` gives pinned product SHA, QA event SHA/ref, run and attempt.
  `sources.txt` records the checked-out harness SHA and pinned archived product; compare
  them with GitHub before using any proof. The archive comes from the product commit, not
  the QA files. The runner uses the staged fixtures only in its disposable app/test build.
- `bootstrap.log`, `hosted.log`, build/test and capture logs, simulator/device and Xcode
  records, native MP4 and xcresult, fixture’s HTTP log, original/copy DB snapshots or raw
  partial test DBs and sidecars are uploaded when present, including on ordinary failure.
  Partial evidence is not a pass; forced runner loss may prevent upload.
- Require the native verdict, then inspect the actual clip. A test that never reaches
  Add, a full process relaunch and native Queue Play is not usable proof. Existing
  product PR CI on the exact product head is separate; this wrapper does not replace it.
