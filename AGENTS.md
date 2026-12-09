# Oriel coding constraints

These are standing user requirements for this project.

- Keep code short, readable and direct. Remove unnecessary code rather than
  compressing it into harder-to-read expressions.
- Return early when an operation changes nothing, before allocating, parsing,
  copying, scanning or publishing data.
- Keep one clear owner of mutable state. Reuse existing data and components;
  update only the part that changed.
- Avoid unnecessary abstraction, dependencies, generic event buses, cache
  frameworks, background polling and chains of indirect callbacks.
- Create expensive UI only when needed and release inactive views. User input
  must not trigger redundant work on every movement or repeated notification.
- Preserve functionality, accessibility, profile/private isolation, credential
  consent and persistence guarantees when simplifying code.
- Verify changed behavior with focused regressions and the existing build gates.
  Report measured work separately from assumptions about CPU, allocations or RAM.

The ownership map and existing contracts are in `ARCHITECTURE.md`; the detailed
performance constraints are in `docs/performance-foundations.md` and
`docs/performance-completion.md`.
