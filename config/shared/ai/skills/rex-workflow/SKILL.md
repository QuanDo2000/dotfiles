---
name: rex-workflow
description: Manage the lifecycle of Rex panes and tabs opened for task commands, including cleanup after success, failure, or cancellation. Use alongside the Rex CLI skill.
---

# Rex workflow

- Use the Rex skill for CLI mechanics. Record the session and pane or tab IDs you create so you can close only your own resources.
- Once commands finish, verify the outcome and note any useful results or log paths. Close the panes you opened, or the whole tab if you opened it and it contains no user-owned panes. Verify they are gone.
- Leave existing user panes alone. If a pane must stay open for user input or running work the user wants to keep, say why and close it when it is no longer needed.
