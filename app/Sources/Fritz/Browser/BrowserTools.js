// Evaluated as a function expression in a private world, never the page's own world.
// All DOM references, continuation positions and action evidence stay in this tab.
function browserTools(request) {
    "use strict";
    const {phase, action, origin, session, token, elementID, value, cursor, reveal} = request;
    const reply = JSON.stringify;
    const blocked = error => reply({status: "blocked", error});
    const stale = () => blocked("The page or control changed. Inspect the page again.");
    const unknown = () => reply({status: "unknown", error: "The action may have run. Check the page before acting again."});
    const granted = new URL(origin);
    if (location.protocol !== granted.protocol || location.origin !== granted.origin)
        return phase === "verify" ? unknown() : blocked("The tab left the referenced website. Mention it again to grant access.");

    const store = Symbol.for("Fritz.browserSnapshots");
    if (!globalThis[store]) {
        globalThis[store] = new Map();
        addEventListener("pagehide", () => {
            for (const key of snapshots.keys()) forget(key);
        });
    }
    const snapshots = globalThis[store];
    function forget(key) {
        clearTimeout(snapshots.get(key)?.timer);
        snapshots.get(key)?.observer?.disconnect();
        snapshots.delete(key);
    }
    function remember(entry) {
        forget(session);
        if (snapshots.size >= 16) forget(snapshots.keys().next().value);
        entry.expires = performance.now() + 120_000;
        snapshots.set(session, entry);
        entry.timer = setTimeout(() => {
            if (snapshots.get(session) === entry) forget(session);
        }, 120_000);
    }

    const control = 'a[href], button, input:not([type=hidden]), textarea, select, summary, ' +
        '[role=button], [role=link], [role=checkbox], [role=radio], [role=switch], [role=tab]';
    const dialog = 'dialog[open], [role=dialog], [role=alertdialog]';
    const group = dialog + ', form, fieldset, tr, [role=row], li, [role=listitem], article';
    const privateText = 'script, style, noscript, template, iframe, object, input, textarea, select, ' +
        '[contenteditable]:not([contenteditable=false]), [role=textbox i], [role=searchbox i]';
    const visible = el => el.isConnected && el.getClientRects().length > 0
        && el.checkVisibility({checkOpacity: true, checkVisibilityCSS: true})
        && !el.closest('[inert], [aria-hidden=true i]');
    const modal = document.querySelector("dialog:modal") ??
        Array.from(document.querySelectorAll('[aria-modal=true i]')).reverse().find(el => el.matches(dialog) && visible(el));
    const root = modal ?? document.body;
    const previous = snapshots.get(session);
    const current = root && previous?.root === root && previous.url === location.href && performance.now() < previous.expires;
    if (phase === "verify" && !current) return unknown();
    if (!root || (!current && (phase !== "inspect" || cursor || reveal))) return stale();

    let truncated = false;
    let handoff = false;
    function clean(text, limit = 120) {
        if (!text) return "";
        if (text.length > limit * 4) truncated = true;
        const normalized = text.slice(0, limit * 4).replace(/[\s\u0000-\u001f]+/g, " ").trim();
        if (normalized.length > limit) truncated = true;
        return normalized.slice(0, limit).replace(/[\uD800-\uDFFF]/gu, "\uFFFD");
    }
    const fact = (value, source = "html") => ({value, source});
    const attr = (el, key) => clean(el.getAttribute(key));
    function visibleText(node, owner) {
        const parent = node.parentElement;
        if (!parent || parent.closest(privateText) || !visible(parent)) return "";
        const enclosing = parent.closest(control);
        if (enclosing && enclosing !== owner) return "";
        return node.nodeValue;
    }
    // Never read innerText from a container that might include an editor.
    function hint(el) {
        if (!el || !visible(el) || el.closest(privateText)) return "";
        const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
        const words = [];
        let node;
        while ((node = walker.nextNode())) {
            if (words.length === 64) { truncated = true; break; }
            words.push(clean(visibleText(node, el.matches(control) ? el : null)));
        }
        return clean(words.join(" "));
    }
    function ariaName(el) {
        const ids = el.getAttribute("aria-labelledby");
        if (ids) {
            if (ids.length > 512) truncated = true;
            const parts = ids.slice(0, 512).trim().split(/\s+/);
            if (parts.length > 8) truncated = true;
            const names = [];
            for (const id of new Set(parts.slice(0, 8))) {
                const label = document.getElementById(id);
                if (label && root.contains(label) && label !== el) names.push(hint(label));
            }
            const text = clean(names.join(" "));
            if (text) return fact(text, "aria");
        }
        const label = attr(el, "aria-label");
        return label ? fact(label, "aria") : undefined;
    }
    function nameOf(el) {
        const aria = ariaName(el);
        if (aria) return aria;
        const labels = el.labels;
        if (labels?.length > 4) truncated = true;
        const label = labels && clean(Array.prototype.slice.call(labels, 0, 4).map(hint).join(" "));
        if (label) return fact(label, "html");
        const text = hint(el);
        if (text) return fact(text, "visible_text");
        // For native input buttons the value attribute is their caption.
        // Never inspect a text field's current or initial value.
        if (el.matches("input[type=button], input[type=submit], input[type=reset]")) {
            const caption = attr(el, "value");
            if (caption) return fact(caption);
        }
        const fallback = attr(el, "placeholder") || attr(el, "title") || attr(el, "name");
        return fallback ? fact(fallback) : undefined;
    }
    function roleOf(el) {
        const role = attr(el, "role");
        if (role) return fact(role, "aria");
        if (el.localName === "input") {
            if (["button", "reset", "submit", "image"].includes(el.type)) return fact("button");
            if (["text", "email", "tel", "url"].includes(el.type)) return fact("textbox");
            return fact(el.type);
        }
        return fact(({a: "link", textarea: "textbox", tr: "row", li: "listitem", fieldset: "group"})[el.localName] || el.localName);
    }
    const groups = new Map();
    function contextOf(el) {
        const path = [];
        for (let parent = el.parentElement?.closest(group); parent && root.contains(parent);
             parent = parent.parentElement?.closest(group)) {
            if (path.length === 4) { truncated = true; break; }
            if (!groups.has(parent)) {
                const header = parent.querySelector(":scope > legend, :scope > th, :scope > [role=rowheader], :scope > h1, :scope > h2, :scope > h3");
                const text = hint(header) || (parent.matches("tr, li, [role=row], [role=listitem]") ? hint(parent) : "");
                const name = ariaName(parent) || (text ? fact(text, "visible_text") : undefined);
                groups.set(parent, {role: roleOf(parent), name});
            }
            path.unshift(parent);
        }
        return path;
    }

    function statesOf(el) {
        const states = {};
        for (const key of ["checked", "expanded", "pressed", "selected", "required"]) {
            const raw = el.getAttribute("aria-" + key)?.toLowerCase();
            if (raw === "true" || raw === "false") states[key] = fact(raw === "true", "aria");
            if (raw === "mixed" && (key === "checked" || key === "pressed")) states[key] = fact(raw, "aria");
        }
        if (el.matches('input[type=radio], input[type=checkbox]')) {
            states.checked = fact(el.indeterminate ? "mixed" : el.checked);
        }
        if (el.matches("details > summary")) states.expanded = fact(el.parentElement.open);
        if (el.matches(":required")) states.required = fact(true);
        if (el.matches(":disabled")) states.disabled = fact(true);
        else if (el.closest('[aria-disabled=true i]')) states.disabled = fact(true, "aria");
        if (!states.disabled && !el.readOnly && !el.matches('[aria-readonly=true i]') && (el instanceof HTMLTextAreaElement ||
            (el instanceof HTMLInputElement && ["text", "search", "email", "tel", "url", "number"].includes(el.type)))) {
            states.editable = fact(true);
        }
        return states;
    }

    const sensitive = /password|passcode|one[-_ ]?time[-_ ]?(code|pin)|(?:^|[^a-z])(?:otp|pin|cvv|cvc|captcha)(?:$|[^a-z])|(?:verification|security|auth)[-_ ]?code|(?:^|\s)cc-|card[-_ ]?(?:number|expiry|cvc|cvv)|credit[-_ ]?card/i;
    const protectedInputs = new Map();
    function protectedInput(el) {
        if (!protectedInputs.has(el)) {
            const sensitiveField = el.matches('input[type=password], input[type=file]') ||
                [el.autocomplete, el.id, el.name, el.placeholder, nameOf(el)?.value].some(text => text && sensitive.test(text));
            protectedInputs.set(el, sensitiveField);
        }
        return protectedInputs.get(el);
    }
    const protectedForms = new Map();
    function needsUser(el) {
        const form = el.form || el.closest("form");
        if (form && !protectedForms.has(form)) {
            const fields = Object.getOwnPropertyDescriptor(HTMLFormElement.prototype, "elements").get.call(form);
            // Never offer submission of a form we could not check in full.
            if (fields.length > 1200) truncated = true;
            protectedForms.set(form, fields.length > 1200 || Array.prototype.some.call(fields,
                field => field.matches("input:not([type=hidden]), textarea") && protectedInput(field)));
        }
        return protectedForms.get(form) || protectedInput(el);
    }

    function geometry(el) {
        const rect = el.getBoundingClientRect();
        let left = Math.max(0, rect.left), top = Math.max(0, rect.top);
        let right = Math.min(innerWidth, rect.right), bottom = Math.min(innerHeight, rect.bottom);
        for (let p = el.parentElement; p && p !== document.body; p = p.parentElement) {
            const style = getComputedStyle(p);
            if (style.overflowX === "visible" && style.overflowY === "visible") continue;
            const clip = p.getBoundingClientRect();
            if (style.overflowX !== "visible") {
                left = Math.max(left, clip.left);
                right = Math.min(right, clip.right);
            }
            if (style.overflowY !== "visible") {
                top = Math.max(top, clip.top);
                bottom = Math.min(bottom, clip.bottom);
            }
        }
        if (right <= left || bottom <= top) return null;
        return {x: (left + right) / 2, y: (top + bottom) / 2,
                bounds: [rect.x, rect.y, rect.width, rect.height, left, top, right, bottom]};
    }
    function receivesInput(el, point) {
        if (!point || getComputedStyle(el).pointerEvents === "none") return false;
        const hit = document.elementFromPoint(point.x, point.y);
        return hit && el.contains(hit) && hit.closest(control) === el;
    }
    function candidate(el) {
        if (!(el instanceof HTMLElement) || !el.matches(control) || !visible(el)
            || el.closest('[contenteditable]:not([contenteditable=false]), a[download]')
            || (el.matches("a") && !["http:", "https:"].includes(el.protocol))) return false;
        const rect = el.getBoundingClientRect();
        return rect.width > 0 && rect.height > 0;
    }
    function describe(el) {
        const path = contextOf(el);
        const node = {role: roleOf(el), name: nameOf(el), states: statesOf(el)};
        const form = el.form ?? el.closest("form");
        // Compare private identity hints locally. Never serialize destinations or form data.
        const key = reply([node.role, node.name, el.id, el.type, el.name, el.href, el.target, el.formAction, el.formMethod,
            form?.action, form?.method, el.dataset.id, el.dataset.key, el.getAttribute("aria-controls"),
            path.map(p => [groups.get(p), p.id, p.dataset.id, p.dataset.key, p.getAttribute("aria-rowindex")])]);
        return {el, path, node, key, form, states: reply(node.states)};
    }
    function sameTarget(live, saved) {
        return live.key === saved.key && live.form === saved.form
            && live.path.length === saved.path.length && live.path.every((p, i) => p === saved.path[i]);
    }
    function resolve(id) {
        const saved = previous.targets.get(id);
        if (!saved || !root.contains(saved.el) || !candidate(saved.el)) return null;
        if (needsUser(saved.el)) { handoff = true; return null; }
        const live = describe(saved.el);
        if (!sameTarget(live, saved) || reply(live.node.states) !== saved.states) return null;
        return live;
    }
    const unavailable = () => handoff
        ? reply({status: "blocked", handoff: true, error: "This step needs the user. Stop and ask them to continue in the tab."})
        : stale();

    function inspect() {
        let start, end;
        if (cursor) {
            const next = previous.next;
            if (!next || cursor !== previous.token || !root.contains(next.start)) return stale();
            ({start, end} = next);
        } else if (reveal) {
            const target = resolve(reveal);
            if (!target) return unavailable();
            start = target.el;
            start.scrollIntoView({behavior: "instant", block: "center", inline: "nearest"});
        }
        forget(session);

        const limit = 36;
        const controls = [];
        const actionable = [];
        let disabled = 0;
        const text = [];
        let remaining = 6500;
        const walker = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT);
        if (start) walker.currentNode = start;
        let item = start ?? walker.nextNode();
        const deadline = performance.now() + 150;
        let visited = 0;
        // Keep a real traversal position. If we ran out of time, never present
        // the last scanned control as the end of the document.
        while (item && item !== end && visited++ < 1200 && performance.now() < deadline) {
            if (item.nodeType === Node.TEXT_NODE) {
                const words = clean(visibleText(item, null), remaining);
                if (words) {
                    text.push(words);
                    remaining = Math.max(0, remaining - words.length - 1);
                }
            } else if (candidate(item)) {
                if (needsUser(item)) {
                    handoff = true;
                } else if (item.matches(":disabled") || item.closest('[aria-disabled=true i]')) {
                    if (++disabled <= 12) controls.push(item);
                    else truncated = true;
                } else {
                    if (cursor && actionable.length === limit) break;
                    actionable.push(item);
                    controls.push(item);
                }
            }
            item = walker.nextNode();
        }
        const incomplete = item && item !== end;
        const split = !incomplete && actionable.length > limit;
        const continuation = actionable[split ? limit - 6 : limit] ?? (incomplete ? item : null);
        const tail = split ? actionable.at(-6) : null;
        const next = continuation ? {start: continuation, end: tail ?? end} : null;
        const nodes = [];
        const targets = new Map();
        if (text.length) nodes.push({role: fact("text"), text: text.join(" ")});
        const stack = [];
        function gap(message) {
            stack.length = 0;
            nodes.push({role: fact("gap"), text: message});
            truncated = true;
        }
        if (start) gap("Earlier content omitted.");
        let omitted = false;
        for (const el of controls) {
            if (el === continuation) {
                omitted = true;
                if (split) gap((actionable.length - limit) + " controls omitted. Use next_cursor.");
            }
            if (el === tail) omitted = false;
            if (omitted) continue;
            const target = describe(el);
            const {path, node} = target;
            let children = nodes;
            for (const [depth, parent] of path.entries()) {
                if (stack[depth]?.parent !== parent) {
                    stack.length = depth;
                    const groupNode = {...groups.get(parent), children: []};
                    children.push(groupNode);
                    stack.push({parent, groupNode});
                }
                children = stack[depth].groupNode.children;
            }
            stack.length = path.length;
            if (!node.states.disabled) {
                node.ref = token + ":" + targets.size;
                if (!geometry(el)) node.states.offscreen = fact(true);
                targets.set(node.ref, target);
            }
            children.push(node);
        }
        if (incomplete) gap("More content remains. Use next_cursor.");
        else if (end) gap("Later controls were shown in the initial inspection.");

        const snapshot = {token, root, url: location.href, targets, next};
        if (next) {
            // A continuation must never walk a reordered document by ordinal.
            snapshot.observer = new MutationObserver(() => {
                snapshot.next = null;
                snapshot.observer.disconnect();
            });
            snapshot.observer.observe(root, {subtree: true, childList: true, characterData: true, attributes: true});
        }
        remember(snapshot);
        return reply({snapshot_id: token, title: clean(document.title, 200), url: clean(location.href, 2000),
            nodes, truncated, next_cursor: next ? token : undefined, handoff});
    }
    if (phase === "inspect") return inspect();

    if (phase === "verify") {
        const pending = previous.pending;
        if (!pending || pending.token !== token) return unknown();
        forget(session);
        const {el, node} = pending.target;
        const dispatched = {performed: true, status: "dispatched"};
        if (!el.isConnected || !root.contains(el) || needsUser(el)) return unknown();
        const after = describe(el);
        if (!sameTarget(after, pending.target)) return unknown();
        if (action === "fill_field") {
            if (!after.node.states.editable) return unknown();
            const accepted = el.value === value;
            return reply(accepted ? {performed: true, status: "verified", accepted}
                                  : {...dispatched, accepted, error: "The field did not retain the requested text. Check the page."});
        }
        for (const key of ["checked", "expanded", "pressed", "selected"]) {
            const before = node.states[key]?.value;
            const actual = after.node.states[key]?.value;
            if (before !== undefined && actual !== undefined && before !== actual) {
                return reply({performed: true, status: "verified", state: {[key]: actual}});
            }
        }
        return reply(dispatched);
    }

    const target = resolve(elementID);
    if (!target) return unavailable();
    const {el, node} = target;
    if (action === "fill_field" && !node.states.editable)
        return blocked("Choose an editable text field from the inspection.");
    const point = geometry(el);
    if (!point) return blocked("The control is offscreen. Use inspect_page with reveal and check the new reference.");
    if (!receivesInput(el, point)) return blocked("The control is covered or cannot receive input. Inspect the page again.");
    const sameBounds = (a, b) => b && a.bounds.every((x, i) => Math.abs(x - b.bounds[i]) < 0.5);
    if (phase === "probe") {
        const probe = {token, point, stable: true, started: performance.now()};
        previous.probe = probe;
        // Animation frames are supplemental samples only. They never trigger an action.
        function sample(remaining) {
            if (previous.probe !== probe || snapshots.get(session) !== previous) return;
            probe.stable &&= sameBounds(point, geometry(el));
            if (remaining > 0) requestAnimationFrame(() => sample(remaining - 1));
        }
        requestAnimationFrame(() => sample(1));
        return reply({ready: true});
    }

    const probe = previous.probe;
    if (phase !== "dispatch" || probe?.token !== token) return stale();
    forget(session);
    if (!probe.stable || !sameBounds(probe.point, point) || performance.now() - probe.started > 1500)
        return blocked("The control did not stay in place. Inspect again when the page settles.");

    // Consume all references before the first event. Keep only local evidence
    // for this particular invocation; a second dispatch cannot reuse it.
    remember({root, url: location.href, targets: new Map(), pending: {token, target}});
    if (action === "click_element") {
        el.click();
    } else if (action === "fill_field") {
        const prototype = el instanceof HTMLTextAreaElement ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
        const setValue = Object.getOwnPropertyDescriptor(prototype, "value").set;
        const old = el.value;
        setValue.call(el, value);
        if (el.value !== value) {
            setValue.call(el, old);
            forget(session);
            return blocked("The field rejected the requested text.");
        }
        el.dispatchEvent(new Event("input", {bubbles: true, composed: true}));
        if (el.isConnected) el.dispatchEvent(new Event("change", {bubbles: true}));
    } else return stale();
    return reply({performed: true, status: "dispatched"});
}
