# Squid task navigation

Start with [the current handoff](../CONTINUE.md), [DESIGN.md](../DESIGN.md),
and [PLAN.md](../PLAN.md).

Current compiler and runtime tracks:

- [CONCURRENCY_VNEXT.md](CONCURRENCY_VNEXT.md): `#kernel`, `#process`, and deterministic parallel work
- [FAST_COMPILE.md](FAST_COMPILE.md): incremental reuse and sub-second compile tracks
- [PERFORMANCE_IDEAS.md](PERFORMANCE_IDEAS.md): benchmark and optimizer backlog

The [language specification](../docs/language/spec.md) documents current syntax
and ownership rules. The original task plans and their qualification records
are preserved in the 9be4210a archive:

- [Owned-storage memory model](https://github.com/mewhhaha/squid-lang/blob/9be4210ab286141b31a23e4e6b2f4cf147efcc4b/tasks/MEMORY_MODEL.md)
- [vNext language coherence](https://github.com/mewhhaha/squid-lang/blob/9be4210ab286141b31a23e4e6b2f4cf147efcc4b/tasks/LANGUAGE_COHERENCE.md)
- [Scoped backend retirement](https://github.com/mewhhaha/squid-lang/blob/9be4210ab286141b31a23e4e6b2f4cf147efcc4b/tasks/DELETE_SCOPED.md)

Earlier archived task logs remain available in pinned Git history
([earlier task program](https://github.com/mewhhaha/squid-lang/blob/e2fbe95b4ece3e2d4fd442d95274bb6156815705/tasks/README.md)).

For documentation-only edits, check formatting, links and `git diff --check`.
For code changes, follow [AGENTS.md](../AGENTS.md) and the active task's
affected checks, then its final qualification requirements. Compiled
inventories, executed tests, historical passes and pending checks must remain
distinct.
