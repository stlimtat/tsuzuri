# Agents merge on an independent verifier's PASS

An autonomous run may merge its own pull request once CI is green and a **verifier**, a fresh agent that didn't write the change, has given a PASS on the latest commit. This amends ADR 0002, under which Tier 2–3 pull requests waited for lead review. The slices of a milestone depend on each other (M3.1 to M3.9), so a run that stops at each merge can't get past one slice while the Lead is away. The Lead confirmed the rule on 2026-12-28.

The approach follows Lauren Tan's pstack playbooks, where "only a verdict from an agent that did not write the code counts" and "green CI and an approving bot review are not verdicts" ([shipping](https://github.com/cursor/plugins/blob/main/pstack/skills/poteto-mode/playbooks/shipping.md)). It is stricter in one place: anything `specs/` and the ADRs don't cover goes to the Lead.

## Considered Options
- Only the Lead merges (rejected: every dependent slice waits for the Lead)
- Agents merge on green CI alone (rejected: the UI test jobs don't block CI, so a pull request with failed UI tests can look green)
- The PASS as a comment only (rejected: nothing stops an agent that has lost its context from merging without one)

## Consequences
- The Lead still merges changes to the shared model, any package's public interface, `CONTEXT.md`, `specs/`, `docs/adr/`, dependencies, CI, the gate itself, or code that only a physical device can verify (`specs/00-overview.md` §7.6). The rest of ADR 0002 stands.
- `main` requires the commit status **Verifier**, posted by `scripts/verdict.sh`, beside the CI checks. A status belongs to one commit, so a push after a PASS needs a new verdict.
- The requirement has to cover administrators, because agents use the Lead's account. The Lead can't skip it either, short of switching it off.
- The gate stops mistakes, not misuse: an agent on the Lead's account could post its own PASS.
- The UI test jobs stay non-blocking in CI, as GitHub is short of the runners they need. The verifier gives no PASS until both suites have passed, on GitHub or on a Mac.
