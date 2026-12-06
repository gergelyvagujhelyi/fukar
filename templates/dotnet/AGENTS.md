# Agent instructions

## Commands

- Install: `dotnet restore`
- Build: `dotnet build`
- Test (all): `dotnet test`
- Test (one class): `dotnet test --filter "FullyQualifiedName~ClassName"`
- Format the files you changed: `dotnet format whitespace --include <relative paths>`

## Project facts

- TODO a rule new code must follow that the existing code doesn't make obvious.
- TODO paths that are generated, frozen, or off limits.

## Code structure

Structured programming in Dijkstra's sense: a reader should be able to check the code by reading it top to bottom. This applies to code you write or substantially change. Don't restructure older code uninvited, and don't lengthen a method that is already over a limit.

- One job per method, within 160 lines, 6 levels of nested `if`, `switch`, loops, or `try`, and 6 parameters. These are ceilings, not targets: keep methods well below them wherever the code allows. Over a limit, extract a named method; never compress code to fit.
- Use only sequence, selection, and loops. Put guard clauses at the top, then return at the end or from the branches of a final `if`/`switch`.
- Express searches, filters, and aggregations with LINQ (`Any`, `All`, `First`, `Where`, `Select`, `Sum`) instead of hand-written loops. Use a plain loop for side effects and for `await`. A loop that must stop early goes in its own small method. That method may return from inside the loop, as the one exception to the return rule above.
- Exceptions signal errors. Normal flow uses return values.
- Await tasks instead of blocking on them with `.Result` or `.Wait()`, and use `async void` only for event handlers.
- Write top-down: each method is a short list of steps at one level of abstraction. Keep computing apart from I/O, and keep dependencies pointing one way.
- One meaning per variable, the smallest scope, no mutable static state.

## Working rules

- Read the code you will change, its callers, and its tests first, and match an existing example. Check an API against the installed package version before using it from memory.
- Fix the cause, not the symptom. Never weaken a check to get a pass: no skipped or loosened tests, no `!` to silence a nullable warning, and no suppressed warnings (`#pragma warning disable`, `[SuppressMessage]`). For a nullable warning, check for null, make the type nullable, or mark the member `required`. The one exception is `= null!` on a member a framework sets, such as an EF Core property, where existing code already does it.
- Keep the diff to what the task needs. When you change a signature or a data shape, update every use.
- A behavior change comes with a test that fails without it.
- Before reporting done, format the files you changed, then run the build and the tests that cover your change, and re-read your diff against these rules. Then report the commands you ran, what they returned, and anything you could not verify.
- Keep passwords, keys, and tokens out of code and `appsettings*.json`; use user secrets or environment variables.
- Never commit or push changes without explicit user instruction.
- Ask before anything irreversible, any dependency change, or any change to an API that other services or clients call, or to a database schema. Otherwise finish the whole request without stopping to ask.
