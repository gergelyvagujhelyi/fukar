# Agent instructions

## Commands

- Install: `TODO`
- Test (all): `TODO`
- Test (a single file): `TODO`
- Typecheck and lint (check only, changes no file): `TODO`
- Build: `TODO`

## Project facts

- TODO a convention new code must follow.
- TODO a reference file that shows the house style.
- TODO paths that are generated, frozen, or off limits.

## Code structure

Structured programming in Dijkstra's sense: a reader should be able to check the code by reading it top to bottom. This applies to code you write or substantially change. Don't restructure older code uninvited, and don't lengthen a function that is already over a limit.

- One job per function, within 40 lines, 3 levels of nesting, and 4 parameters (limits for logic, not for data tables or declarative configuration). Over a limit, extract a named function; never compress code or suppress the lint rule to fit.
- Use only sequence, selection, and loops. Put guard clauses at the top, then return at the end or from the branches of a final `if`/`match`.
- A loop ends through its condition. Avoid `break` and `continue`. The one exception is a search: a function whose whole body is a single loop may return as soon as it has its answer. No `goto`, and no exceptions as control flow.
- If a rule would force a flag variable or a contorted condition, extract a function instead.
- Write top-down: each function is a short list of steps at one level of abstraction. Keep computing apart from I/O, and keep dependencies pointing one way.
- One meaning per variable, the smallest scope, no mutable global state.
- For any non-trivial loop, know what stays true on each iteration and why it ends. Passing tests are evidence, not proof.

## Working rules

- Read the code you will change, its callers, and its tests first, and match an existing example. Check an API against the installed version before using it from memory.
- Fix the cause, not the symptom. Never weaken a test, a type, or a lint rule to get a pass.
- Keep the diff to what the task needs. When you change a signature or a data shape, update every use.
- A behavior change comes with a test that fails without it.
- Before reporting done, run the tests, typecheck, and lint, and re-read your diff against these rules. Then report the commands you ran, what they returned, and anything you could not verify.
- Ask before anything irreversible, any dependency change, or any change to a public API or schema.
