# Linear integration plan

User request

> Plan a deep Linear app integration.. Allow Linear inbox messages to flow into our Inbox. Allow viewing issues and projects and teams. Create a plan, don't implement.

No delegated prompts.

## Follow-up

> Verify how Linear identifies grouped Inbox notifications when new activity arrives, and update the plan with what you find. Don’t implement yet.

## Live test requests

> Run the before-and-after test in a Linear test workspace. Check which notification UUID the Inbox returns when a second event joins the same group, and update the plan with the result. Don’t implement yet.

> open the auth and i will connect and then you check it

> connected, run the Inbox test and update the plan with what you find

> Open Linear in my browser and I’ll select the test workspace. Then run the before-and-after Inbox test and update the plan with the UUIDs you observe.

> Ready, I’ve selected the test workspace. Run the before-and-after Inbox test and update the plan with the UUIDs you observe.

> First mention sent on REL-5. Capture the Inbox notification UUID and tell me when to send the second mention.

> Second mention sent on REL-5. Check which notification UUID the Inbox uses now, compare it with the first, and update the plan.

> Query `inboxNotifications` directly for REL-5 in the test workspace. Check which of the two UUIDs it returns for the grouped row and update the plan with the result. Don’t implement yet.

> Ready. Check which UUID `inboxNotifications` returned for REL-5 and update the plan with the result.

> update the plan to try to avoid polling
