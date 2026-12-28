# Grok Bot wake-action verification map

Read this index, then use the matching feature file as the recipe. Commands and evidence rules are in [SKILL.md](../SKILL.md).

- Every recipe is `VS_RUN_ID=<name> $V drive <feature>`, after `$V build` and a passing `$V doctor`.
- Never drive the user's installed tray, run `make win-publish`, or open `grokbot://`.
- What needs the Grok Bot app, Launch Services, rundll32 or a real webhook receiver is reported as not verified, with that reason. A matching string does not verify it.

Each feature file has an H1 title, one paragraph of user-visible behavior, then exactly four H2 sections: `Sub-features`, `How to get to it (user POV)`, `Driving it with verify.sh`, `Gotchas`.

## Features

- [Wake-action URL composition](./wake-action-url.md): the default `input=` query item.
- [Grok Bot prompt link](./grokbot-prompt-link.md): `inputParam=text` on `grokbot://app/v1/prompt`.
- [Grok Bot text limits](./grokbot-text-limits.md): line breaks and the 1000-character encoded cap.
- [Webhook delivery](./webhook-post.md): an action with `tokenEnv` POSTs `fields` and opens no URL.
- [Automatic sessions never open action URLs](./automatic-no-action-url.md): the wake-acceptance safety gate.
- [Example config and docs](./grokbot-config-docs.md): `config.example.grokbot.json` and the setup docs.
