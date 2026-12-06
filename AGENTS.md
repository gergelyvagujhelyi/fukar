# Agent instructions

How to work in this repository. Project facts come first, then the code-structure standard, then the working method. All of it applies to every change, scaled to its size: a one-line fix still needs the check and the report, but not a plan.

## Commands

- Install dependencies: `TODO`
- Run the full test suite: `TODO`
- Run a single test file or test: `TODO`
- Typecheck: `TODO`
- Lint and format check (reports only, changes no file): `TODO`
- Format the files you changed: `TODO`
- Build: `TODO`

## Project facts

Things you can't learn by reading the code.

- TODO convention. Example: "Money is integer cents everywhere. Never use floats for amounts."
- TODO reference code. Example: "`billing/invoice.py` and its tests show the structure new code should have."
- TODO misleading code. Example: "`api/v1/` is frozen, bug fixes only. New endpoints follow the pattern in `api/v2/`."
- TODO generated or protected paths. Example: "`gen/` is overwritten by `make proto`. Edit the `.proto` files instead."
- TODO environment. Example: "Integration tests need the database from `docker compose up db`."

## Code structure

The standard is structured programming in Dijkstra's sense: code built so that a reader can convince themselves it is correct by reading it from top to bottom. It applies to code you write or substantially change.

### Size

- A function does one thing, which you can state in one sentence without "and". If you can't, split it.
- A function has at most 40 lines of body, 3 levels of nested control structure, and 4 parameters. The limits are for logic, not for data tables or declarative configuration.
- When you reach a limit, decompose: extract a named function or invert a condition. Never compress code to fit, and never suppress the lint rule.
- A file holds one cohesive unit. Past about 400 lines, look for the second module inside it.

### Control flow

- Build functions from three shapes only: sequence, selection (`if`, `switch`, `match`), and repetition (loops). Every block is entered at its top and left at its bottom, apart from the guard and search exits below.
- Check preconditions first and return or raise there. After those guards, return only at the end of the function, or from the branches of one final `if`/`match` that is its last statement. Never return from inside a loop (except in a search, next rule) or from deeper nesting.
- A loop's header says when it ends. Avoid `break` and `continue`; skip items by filtering what you iterate over. The one exception is a search: a function whose whole body is a single loop may return as soon as it has its answer.
- No `goto` or labeled jumps, and no exceptions for ordinary control flow. An exception thrown to steer normal execution is a jump whose destination the reader cannot see.
- If following these rules would take a flag variable or a contorted condition, extract a function instead.

### Decomposition

- Write top-down. A function reads as a short list of steps at one level of abstraction, each step a simple statement or a call to a well-named function one level below. Don't put a business rule and byte-level or SQL-level detail in the same body.
- Keep deciding apart from doing. Code that computes a result does not also talk to the database, network, or filesystem: gather the inputs, compute in pure functions, then act on the result.
- Dependencies point one way. A lower layer never imports from a higher one, and modules never form a dependency cycle.
- Names carry the meaning. Name a function for what it returns or does, make a boolean read as an assertion (`is_empty`), and abbreviate only what the codebase already abbreviates.

### State

- Give each variable one meaning, the smallest scope that works, and a value where it is declared. Prefer immutable values, and never reuse a variable for a second purpose.
- No mutable global state. A function changes only what its name and signature say it changes, and leaves its arguments unmodified unless modifying them is its purpose.

### Reasoning

- For any loop that is more than a plain traversal, know what stays true on every iteration and what guarantees it ends. When the code doesn't make that obvious, say it in a one-line comment above the loop.
- Make each function's contract visible: what it requires and what it guarantees. Use the signature and types first, and a short docstring only for what they cannot express.
- Prefer the obvious construction to the clever one. No nested ternaries, no side effects inside conditions, nothing that depends on evaluation-order subtleties.
- Passing tests show the code is right for the inputs they use. Be able to explain why it is right for every other valid input as well.

### Existing code

- Follow the surrounding code for naming, layout, and idiom. Where it conflicts with the rules above, new code follows the rules.
- Don't restructure code that breaks these rules unless that is the task. When you must change a function that is already over a limit, don't add to it: put the new logic in its own function and mention the old one in your report.

## Before you write code

- Read what you are about to change, along with its callers and its tests. A change that looks right in isolation often breaks a caller you never opened.
- Find an existing example of the same kind of thing (endpoint, component, migration, test) and match its naming, layout, and error handling. Use the helpers that already exist before adding new ones.
- Base every claim about the code on having read it in this session, not on a file's name or on memory. The same goes for libraries: check the installed version and how this repo already uses it before calling an API you only remember.
- For a change that spans several files, write a short plan first: what you will change, in what order, and how you will verify each step. If the request has two reasonable readings that lead to different designs, ask which one is meant before building.

## While you write it

- Fix the cause, not the symptom. For a bug, reproduce it first with a failing test or command, work out why it happens, and fix that.
- Never get a check to pass by weakening it. That rules out special-casing the inputs a test uses, deleting, skipping, or loosening tests, type escapes and lint suppressions (`any`, `# type: ignore`, `eslint-disable`), swallowed errors, and sleeps or retries that hide a race. If you think a test or a requirement is wrong, stop and report it; a workaround hides the disagreement.
- Choose the simplest change that fully solves the problem. Add no options, generality, or indirection for needs nobody has stated; splitting a function into named steps is not that. Check inputs where data enters the system (requests, files, environment) and trust them after that.
- Keep the diff to what the task needs. Leave unrelated code alone even if you would write it differently, and mention it in your report instead.
- When you change a signature, a data shape, a config key, or a public name, search the whole repository for its uses and update every one, including tests, fixtures, and docs.
- A change in behavior comes with a test that fails without the change and passes with it, written like the tests next to it.
- On multi-step work, run the relevant check after each step. An error caught immediately has one possible cause; an error caught at the end has many.
- Comments explain why, not what. Remove debug output, commented-out code, and scratch files before you finish.

## Before you call it done

Go through these in order every time. Skipping them is how unfinished work gets reported as finished.

1. Format the files you changed with the command above. Then run the tests that cover what you changed, then the typecheck and lint commands above, and read the output. An error before the tests start is a failure to investigate, not a pass. If dependencies are missing, install them with the command above and run the check for real.
2. When a check fails, fix the cause. If the same approach has failed twice, stop repeating it: re-read the error, question the assumption behind your fix, and try a different explanation.
3. Re-read your whole diff the way a reviewer would. Check every function you wrote or changed against the Code structure rules. Then look for empty, null, and zero inputs, boundary values, error paths, callers you did not update, behavior you changed without meaning to, and anything unrelated to the task.
4. Finish the whole request. Pause only when you are blocked, when the request has two reasonable readings that lead to different designs, or when the next step is on the "Ask first" list below.

## Report

- What you changed and why, in a few sentences.
- Evidence: the exact commands you ran and what they returned. Write "tests pass" only if you ran them in this session and saw them pass.
- What you could not verify and why, the assumptions you made, and any risk you see. Work that could not be checked here is "unverified", not "done".

## Ask first

- Anything that cannot be undone: deleting data, rewriting git history, force-pushing.
- Adding, removing, or upgrading a dependency.
- Changing a public API, a database schema, or anything under: TODO protected paths.
