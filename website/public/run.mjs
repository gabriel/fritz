// Plays the home page's example run. It follows the app's scheduling rules: a task waits for
// its dependencies, and two tasks overlap only when every chat model is remote.
const PRESETS = {
  openai: {
    plan: ["Astra", "GPT-6.3 Astra"], decision: ["Luna", "GPT-6 Luna"],
    worker: ["Sol", "GPT-6.2 Sol"], fast: ["Luna", "GPT-6 Luna"],
  },
  anthropic: {
    plan: ["Opus", "Claude Opus 5.5"], decision: ["Your choice", "A decision model you connect"],
    worker: ["Sonnet", "Claude Sonnet 5.5"], fast: ["Haiku", "Claude Haiku 5.5"],
  },
  google: {
    plan: ["Carbon", "Gemini 4 Carbon"], decision: ["Your choice", "A decision model you connect"],
    worker: ["Hydrogen", "Gemini 4 Hydrogen"], fast: ["Flash", "Gemini 3.8 Flash"],
  },
  mixed: {
    plan: ["Remote", "The remote model you connect"], decision: ["Local", "An installed decision model"],
    worker: ["Local", "An installed chat model"], fast: ["Local", "An installed chat model"],
    complex: "worker", local: true,
  },
};

const STEPS = {
  plan: { name: "Plan", needs: [], ms: 1000, role: "plan", roleText: "Plan, for splitting up the work",
    reads: "Your conversation and the memories you include", receives: "Your request" },
  route: { name: "Route", needs: ["plan"], ms: 700, role: "decision", roleText: "Decision, for choosing models",
    reads: "Nothing", receives: "The start of each assignment, its source and how many tasks it needs" },
  events: { name: "Saturday’s events", needs: ["route"], ms: 1700, role: "fast", roleText: "Fast, for routine lookups",
    reads: "The calendars you picked, and nothing else", receives: "Its own assignment" },
  deadlines: { name: "Reminders due", needs: ["route"], ms: 1200, role: "fast", roleText: "Fast, for routine lookups",
    reads: "Your reminders, and nothing else", receives: "Its own assignment" },
  ferry: { name: "Ferry times", needs: ["route"], ms: 1900, role: "worker", roleText: "Worker, for general tasks",
    reads: "The web, and nothing else", receives: "Its own assignment" },
  clashes: { name: "Find clashes", needs: ["events", "deadlines", "ferry"], ms: 1500, role: "complex",
    roleText: "Plan, for hard checks", reads: "Nothing", receives: "Its assignment and the three reports" },
  answer: { name: "Answer", needs: ["clashes"], ms: 1300, role: "plan", roleText: "Plan, for writing the reply",
    reads: "Your conversation and the memories you include", receives: "Every worker’s report" },
};

const LABELS = { waiting: "Waiting", running: "Running", done: "Done", stopped: "Stopped" };
const board = document.querySelector("[data-run]");
const status = board.querySelector("[data-status]");
const toggle = board.querySelector("[data-toggle]");
const reply = board.querySelector("[data-reply]");
const detail = board.querySelector("[data-detail]");
const items = Object.fromEntries([...board.querySelectorAll("[data-step]")].map((item) => [item.dataset.step, item]));
const edges = [...board.querySelectorAll("[data-edge]")];

let preset = PRESETS.openai;
let selected = "ferry";
let states = Object.fromEntries(Object.keys(STEPS).map((id) => [id, "done"]));
let timers = [];

function modelFor(id) {
  const { role } = STEPS[id];
  return preset[role === "complex" ? preset.complex ?? "plan" : role];
}

function render() {
  for (const [id, item] of Object.entries(items)) {
    item.dataset.status = states[id];
    item.querySelector("[data-state]").textContent = LABELS[states[id]];
    item.querySelector("[data-model]").textContent = modelFor(id)[0];
    item.querySelector("button").setAttribute("aria-pressed", String(id === selected));
  }
  for (const edge of edges) {
    const [from, to] = edge.dataset.edge.split(" ");
    edge.dataset.status = states[from] !== "done" || states[to] === "stopped" ? "waiting" : states[to];
  }
  const values = Object.values(states);
  const running = Object.keys(STEPS).filter((id) => states[id] === "running");
  board.dataset.phase = values.every((state) => state === "done") ? "done" : running.length ? "running" : "stopped";
  status.textContent = { done: "Finished", stopped: "Stopped. No more calls to any model." }[board.dataset.phase]
    ?? `Running ${running.map((id) => STEPS[id].name).join(" and ")}`;
  toggle.textContent = board.dataset.phase === "running" ? "Stop" : "Run again";
  reply.inert = board.dataset.phase !== "done";
}

function describe() {
  const step = STEPS[selected];
  const role = step.role === "complex" && preset.complex ? "Worker, for every task but routine lookups" : step.roleText;
  detail.querySelector("h3").textContent = step.name;
  const values = [modelFor(selected)[1], role, step.reads, step.receives];
  detail.querySelectorAll("dd").forEach((field, index) => { field.textContent = values[index]; });
}

function schedule() {
  const isTask = (id) => STEPS[id].needs.length && id !== "route" && id !== "answer";
  for (const [id, step] of Object.entries(STEPS)) {
    const busy = Object.keys(STEPS).filter((other) => isTask(other) && states[other] === "running").length;
    if (states[id] !== "waiting" || !step.needs.every((need) => states[need] === "done")) continue;
    if (isTask(id) && busy >= (preset.local ? 1 : 2)) continue;
    states[id] = "running";
    timers.push(setTimeout(() => { states[id] = "done"; schedule(); }, step.ms));
  }
  render();
}

function halt() {
  timers.forEach(clearTimeout);
  timers = [];
}

function play() {
  halt();
  for (const id of Object.keys(states)) states[id] = "waiting";
  schedule();
}

function stop() {
  halt();
  for (const id of Object.keys(states)) if (states[id] !== "done") states[id] = "stopped";
  render();
}

toggle.hidden = false;
toggle.addEventListener("click", () => (board.dataset.phase === "running" ? stop() : play()));

for (const [id, item] of Object.entries(items)) {
  item.querySelector("button").addEventListener("click", () => { selected = id; render(); describe(); });
}

const choices = document.querySelectorAll("[name=preset]");
for (const input of choices) {
  input.addEventListener("change", () => {
    preset = PRESETS[input.value];
    describe();
    if (board.dataset.phase === "running") play(); else render();
  });
}
// Browsers can restore an earlier choice on reload.
preset = PRESETS[[...choices].find((input) => input.checked)?.value ?? "openai"];
render();
describe();

if (!matchMedia("(prefers-reduced-motion: reduce)").matches) {
  const seen = new IntersectionObserver((entries) => {
    if (!entries.some((entry) => entry.isIntersecting)) return;
    seen.disconnect();
    play();
  }, { threshold: 0.6 });
  seen.observe(board.querySelector(".flow"));
}
