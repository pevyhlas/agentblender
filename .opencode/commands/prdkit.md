---
description: Turn a request into a change, continue an open change, or answer from the spec.
---

```text
$ARGUMENTS
```

Read `.prdkit/workflows/protocol.md`, the constitution and its binding policies.
Answer questions from the spec and code.
Go directly to the requested operation:

- `--explore`: no edits.
- Open or build: `.prdkit/workflows/change.md`. `--plan`: change record and
  proportional plan, no implementation. `--execute`: carry out the bounded change.
- `continue`: reconcile State with the checkout via `.prdkit/workflows/resume.md`
  (native reuse per protocol).
- Review, merge or close: `.prdkit/workflows/review.md`.

Apply `.prdkit/workflows/spec.md` to spec edits. Keep pending direction in the
inbox (`.prdkit/workflows/inbox.md`) until incorporated with provenance.
