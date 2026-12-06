# Shared Rust page observation plan

## User requests

1. “I want this to work... I create a request for the inbox that checks a website for specific content, like: if a product is in stock, if a page has changed or other website situations, and then performs an action.

   We have a built in browser for this. How does zeroclaw handle this? How can we adapt with Inbox architecture. Create a plan.”
2. “How does REL interact with web content and expose it for agents and AI.. can we extract that into a library? explain it to me (access the REL repo)”
3. “Should REL be using accessibility stuff to understand web pages?”
4. “Create a plan to extract the page observation and accessibility pieces into a shared library. What stays in REL, and how would Fritz use it with WebKit for Inbox watches?”
5. “is this library built in rust?”
6. “yeah it should be rust, create plan document for all this”

No prompts were delegated.

## Follow-up design requests

- “We dont want to run javascript on the page... for REL we have deep access to the Chromium internals.. assume we can get that in Fritz too.. in fact we can re-use the Chromium CEF framework REL has in Fritz and not have to worry about WKWebView”
- “I don't want a hardcoded watch feature.. I want an agent to be able to access deeply into the browser in order to implement any functionality the user asks for such as seeing if a product was in stock... redo the plan with this in mind”
