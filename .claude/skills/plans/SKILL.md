---
name: plans
description: >
  Handover documents for work in VimAction (a macOS app for system-wide Vim key bindings) that runs across
  several sessions — recorded, resumed and cleaned up.
  Use whenever: (1) a plan for work that will span sessions is settled — "let's go with this plan", "record the plan",
  "이 플랜대로 진행하자", "플랜 기록해줘", or a plan mode result is to be continued in a later session;
  (2) work is picked up again — "where were we?", "what's next?", "이어서 하자", "어디까지 했지?", "다음 뭐 하지?";
  (3) work stops midway — "that's it for today", "오늘은 여기까지", "일단 여기서 멈추자";
  (4) BEFORE starting any work that is not trivial — check whether it belongs to a plan already in progress.
  How to make a plan is not covered here (plan mode and the like do that). The reasons behind decisions belong to the decisions skill, the current structure to the architecture skill.
metadata:
  context-kit-baseline: "2"
  context-kit-language: "en"
---

# Plans — handover documents for work in progress

Purpose: the next session picks the work up without having to find out again how far it got and what comes next.

A stale plan is worse than none. It makes people redo finished work or work in a direction that was dropped. So most of the rules in this skill are about lifetime.

Division of roles:
- This skill: "what is being worked on and what remains" — short-term memory that is deleted when the work is done
- decisions skill: "why it was decided that way". A plan only links to it
- architecture skill: "what is the structure now"

## Recording — when a plan is settled

1. If 3 plans are already active, confirm with the user which existing plans to close (finished or dropped) before making a new one. Plans that are scheduled but not started count too
2. Copy `references/_template.md` to `references/<kebab-case-slug>.md`. No date in the file name or in the document. Git knows when it was created and updated
3. Write at handover level: the goal, what is done, what remains, what the next session must know. Do not write todos that only mean something inside one session, such as a checklist per function
4. Add a row to the table below

## Resuming — when work is picked up again

1. Find the related plan in the table below and read only that document
2. Check whether the plan has fallen behind the real progress. Look at the commits after the one that last changed the plan:
   ```bash
   git log --oneline $(git log -1 --format=%h -- <plan path>)..HEAD
   ```
   If there is output and it disagrees with the plan's "Remaining", fix the plan first or tell the user, then go on
3. Do not redo "Done". Take in the blocked points and cautions in "Context in progress" first, then start from the top of "Remaining"

## Updating — when work advances or stops

- Move finished items to "Done" and bring "Remaining" and "Context in progress" to the current state
- "Done" is one line of result per step. No per-session story, no review process, no account of measurements
- The plan update goes in the same pull request as the code of that work; when the work is committed directly, in the code commit. When the implementation is handed to a worker on its own branch or worktree, the update is still committed on that branch before it is merged. Apart from that, a commit that changes only the plan is made only when there is no code change, as when stopping ("that's it for today")
- Do not write pull request numbers, the fact of a merge, commit hashes or a day-by-day account. Git and GitHub know. Write in "Context in progress" only the temporary state git's log cannot show, such as a work branch or worktree not merged yet
- Decisions made along the way do not pile up in the plan. Send them through the decisions skill's procedure (propose, then approval) and leave only the link. What falls short of the recording criteria goes to a code comment or a why note in architecture. A plan is a document that will be deleted, so a reason written here disappears with it
- "Context in progress" holds only what the next session needs to pick the work up. What will still be true after the plan ends (something the user settled, a constraint learned by measurement, a trap in the tests or tools) moves, in the turn it is learned, to the place that fits (a test, a code comment, architecture, decisions, CLAUDE.md, or another document the project keeps for that kind of fact) and is deleted from the plan. When this section passes 20 lines, that is a sign that things to move have piled up
- Do not link to a plan document from other documents (decisions, architecture, code comments). Plans are deleted, so the link breaks

## Finishing or dropping

1. When nothing seems to remain, ask the user whether it is finished
2. Before deleting, move anything worth keeping that exists only in the plan to the place that fits (a test, a code comment, architecture, decisions, CLAUDE.md, or another document the project keeps for that kind of fact)
3. Once confirmed, delete the plan document and remove its row from the table. There is no archive of finished plans. If needed, recover it from git

Dropping a plan because the direction was abandoned works the same way.

## Writing rules

- One bullet is one line
- A row of the table changes only when a plan is added or deleted. Progress does not go in the row

## Project adjustments

When a rule in this file is changed, write here what changed and why. What is written here overrides the rules above.

- When several people come to run plans at once, add an owner column to the table below, count the active limit per owner, and when resuming look first at the rows of the current git user. Note that change here
- The structure skill is named `architecture` (singular). The template's links use that path too
- The description carries its trigger phrases in both English and Korean. The documents are in English, but the user talks to the agent in Korean

## Active plan table

| Plan | Goal in one line |
|---|---|
| [english-migration.md](references/english-migration.md) | Switch the agent documents, skills, CLAUDE.md, Swift comments, and test and log strings to English |
| [m5-ax-adapter.md](references/m5-ax-adapter.md) | Close M5 with `per_element` per-element overrides and the carried-over auto items (browser element verdicts, value-slice fallback) |
| [normal-mode-exit-key-allowlist.md](references/normal-mode-exit-key-allowlist.md) | Make the automatic Normal → Insert switch on ⌘/⌥ shortcuts happen only for registered key combinations (not started) |
