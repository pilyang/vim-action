# Switch the agent documents and source text to English

## Goal

Everything an agent or contributor reads in this repository is in English: the three context skills (rules, templates, documents, evals), CLAUDE.md, the `.github` comments, and the Swift comments, test names and log messages. The context skills are marked `context-kit-language: "en"`.

## Done

- [x] Surveyed the Korean text and fixed the order of work

## Remaining

- [ ] Fix the glossary (skill terms and domain terms) with the user
- [ ] context-kit upgrade ko → en and baseline 1 → 2: `SKILL.md` ×3, `_template.md` ×3, the CLAUDE.md workflow section
- [ ] Translate the documents: architecture references, decisions references, plans references, `evals.json` (prompts stay in Korean)
- [ ] Translate the rest of CLAUDE.md
- [ ] Translate the `.github` comments (workflows, dependabot, issue template)
- [ ] Translate the Swift text: comments, then `@Test` names and test literals, then log messages and labels
- [ ] (Optional) translate the auto-memory files outside the repository
- [ ] Open the pull request

## Context in progress

- Work branch: `docs/english-migration`, one commit per step, one pull request at the end. This work goes before other work
- context-kit has no language-switch mode: use upgrade with the target language `en` (expected text from `baseline/en/`), then set the marker
- Skill descriptions carry trigger phrases in both English and Korean; record the reason in each skill's "Project adjustments"
- Keep the skill name `architecture` (singular) and the entry document `system-overview.md`
- The worktree `feat-line-end-shorthand-y` will conflict with the Swift step; it rebases after this merges

## Related links

- architecture: [system-overview.md](../../architecture/references/system-overview.md)
