# Treeview magit plans

Use the template ./template.md for creating planning/design docs with implementation details

```markdown
## Implementation checklist

### Planning APIs (§5)

- [x] Expose volume identities and blockers in SWM status.

### State transitions (§1)

- [ ] Require successful `Planning` before a storage-enabled start.
- [ ] Test that starting directly in `Running` reports `PlanningRequired`
  and leaves `startTime` unset.
```

Use `[x]` for outcomes verified in code or tests and `[ ]` for remaining work.
Track each task once. Use separate items when the code can land before its
test, or when part of a feature already works. If another phase owns the work,
link to that phase in the prose.


