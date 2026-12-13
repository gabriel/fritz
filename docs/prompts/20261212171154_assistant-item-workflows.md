## User requests

Check out PR #308 and run `mise dev-open`

Use same side by side view for Linear too.

- Remove the detail views for Inbox, Linear and Github.. Have the rows expand to show more detail when seelcted. Limit the amount of detail only show the most important details so the row isn't too big.
- Let's not replicate what a user can do on the website or app in Github or Linear, the main process of interacting with Fritz should be by typing messages to the AI assistant or from automated workflows the user sets up.
- Add message icon to each row selectable on hover or if selected which allows the user to take an action on that item.
- We want to listen to events and changes from github and linear so we can process changes and trigger events. For example, listen for PR CI failures which will trigger an event that allows the AI assistant to fix the PR.

## Delegated prompt

Monitor PR #308 in gabriel/fritz through completion on its latest pushed head. Fix any failures caused by this change, commit and push fixes and monitor the new head again. Report checks and blockers. Do not merge.
