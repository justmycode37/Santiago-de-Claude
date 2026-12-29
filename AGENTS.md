Keep `README.md` short and high-level—do not dump implementation details, endpoint specs, UI walkthroughs, or verbose feature changelog slop into it; put detailed documentation in `docs/` or the relevant component's README instead.

Before starting, read [the rules](docs/repository.md#the-rules). Run the tests on the machine you are on. No Mac is needed: without one, say in the pull request that the iPhone tests have not run, and do not ask for one. On a Mac they run with `apps/ios/scripts/mac-tests.sh`.

## GitHub Issues

- Before starting repository changes, search issues and open PRs in `justmycode37/Santiago-de-Claude`. Check assignees, comments and branches. Link existing work instead of duplicating it.
- Claim the issue with `@me` and record your branch and scope. Create it if missing. Agents share logins, so recheck the branch and assignment. First claim wins. Withdraw only your own claim, preserving shared assignments.
- Report every bug and follow-up immediately, even outside your task. Update an existing issue or file one with evidence and completion criteria. Leave it unassigned unless taking it on.
- Log blockers. When handing off, record progress and next steps, then release your assignment.
- Link every PR to its issue. Use `Closes #N` when merging resolves the issue and `Refs #N` when work remains.
- If a change leaves a gap on web, iOS or Android, open or update an issue for the missing work and link it in the PR. Also document the gap as required by [the repository rules](docs/repository.md#the-rules).
