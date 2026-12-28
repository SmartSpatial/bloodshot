@AGENTS.md

# This fork (SmartSpatial/bloodshot)

Before writing or changing code, load both skills:

1. `bloodshot`: read [skills/bloodshot/SKILL.md](skills/bloodshot/SKILL.md).
2. `nano-coding`: read [.claude/skills/nano-coding/SKILL.md](.claude/skills/nano-coding/SKILL.md)
   and apply it to every edit.

Where they conflict, AGENTS.md and the `bloodshot` skill win. In particular:

- `./scripts/bloodshot check` is the gate, even where nano-coding calls an edit trivial.
- Its Python advice doesn't apply. This repo is Blood, C23, Obj-C, MSL and WGSL only.
- "End replies in 1–2 lines" never hides a failure, a skipped check or an unverified claim.

This file and `.claude/` belong to the fork. Leave them out of branches meant for
anomalyco/bloodshot.
