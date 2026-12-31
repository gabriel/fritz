// Plays the home page's example run. It follows the app's scheduling rules: a task waits for
// its dependencies, and two tasks overlap only when every chat model is remote.
const PRESETS = {
  openai: {
    plan: ["Astra", "GPT-6.3 Astra"], decision: ["Luna", "GPT-6 Luna"],
    worker: ["Sol", "GPT-6.2 Sol"], fast: ["Luna", "GPT-6 Luna"],
  },
  anthropic: {
    plan: ["Opus", "Claude Opus 5.6"], decision: ["Router", "Connected decision model"],
    worker: ["Sonnet", "Claude Sonnet 5.6"], fast: ["Sonnet", "Claude Sonnet 5.6"],
  },
  google: {
    plan: ["Carbon", "Gemini 4 Carbon"], decision: ["Router", "Connected decision model"],
    worker: ["Helium", "Gemini Helium"], fast: ["Flash", "Gemini 3.8 Flash"],
  },
  mixed: {
    plan: ["Astra", "GPT-6.3 Astra"], decision: ["Decider", "PPLX Decider Flash on this Mac"],
    worker: ["Glimmer", "Muse Glimmer 30B on this Mac"], fast: ["Glimmer", "Muse Glimmer 30B on this Mac"],
    complex: "worker", local: true,
  },
  muse: onOneModel("Glimmer", "Muse Glimmer 30B"),
  qwen: onOneModel("Qwen4", "Qwen4 35B-A3B"),
};

// The named local presets use one model for every role and skip the decision model.
function onOneModel(label, name) {
  const model = [label, `${name} on this Mac`];
  return {
    plan: model, decision: ["Not needed", "No decision model"], worker: model, fast: model,
    complex: "worker", local: true,
    route: { task: "Give every task to the same model.", finding: `${name} handles each task in turn.` },
  };
}

const STEPS = {
  plan: { name: "Plan", needs: [], ms: 1000, role: "plan",
    task: "Work out what matters for the trip.", finding: "Check events, reminders and ferry times, then compare them." },
  route: { name: "Route", needs: ["plan"], ms: 700, role: "decision",
    task: "Match each task to a model.", finding: "Two quick lookups, a web search and a schedule comparison." },
  events: { name: "Saturday’s events", needs: ["route"], ms: 1700, role: "fast",
    task: "Check Saturday’s calendar.", finding: "The dentist ends at 9:00. Lunch with Sam starts at noon." },
  deadlines: { name: "Reminders due", needs: ["route"], ms: 1200, role: "fast",
    task: "Check reminders due on Saturday.", finding: "Return the library books." },
  ferry: { name: "Ferry times", needs: ["route"], ms: 1900, role: "worker",
    task: "Look up Saturday’s ferry timetable.", finding: "The 9:40 arrives at 10:35. The 11:15 arrives at 12:10." },
  clashes: { name: "Find clashes", needs: ["events", "deadlines", "ferry"], ms: 1500, role: "complex",
    task: "Compare the ferry times with Saturday’s plans.", finding: "The 9:40 fits. The 11:15 gets in after lunch starts." },
  answer: { name: "Answer", needs: ["clashes"], ms: 1300, role: "plan",
    task: "Recommend a sailing and explain why.", finding: "Take the 9:40 and return the books on the way." },
};

const ROLES = { plan: "Plan", decision: "Decision", fast: "Fast", worker: "Worker" };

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

function roleFor(id) {
  const { role } = STEPS[id];
  return role === "complex" ? preset.complex ?? "plan" : role;
}

function render() {
  for (const [id, item] of Object.entries(items)) {
    item.dataset.status = states[id];
    item.querySelector("[data-state]").textContent = LABELS[states[id]];
    item.querySelector("[data-model]").textContent = preset[roleFor(id)][0];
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
  describe();
}

function describe() {
  const step = { ...STEPS[selected], ...(selected === "route" && preset.route) };
  const role = roleFor(selected);
  const heading = detail.querySelector("h3");
  if (heading.textContent !== step.name) heading.textContent = step.name;
  const finding = states[selected] === "done" ? step.finding : LABELS[states[selected]];
  const values = [preset[role][1], ROLES[role], step.task, finding];
  detail.querySelectorAll("dd").forEach((field, index) => {
    if (field.textContent !== values[index]) field.textContent = values[index];
  });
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
  item.querySelector("button").addEventListener("click", () => { selected = id; render(); });
}

const choices = document.querySelectorAll("[name=preset]");
for (const input of choices) {
  input.addEventListener("change", () => {
    preset = PRESETS[input.value];
    if (board.dataset.phase === "running") play(); else render();
  });
}
// Browsers can restore an earlier choice on reload.
preset = PRESETS[[...choices].find((input) => input.checked)?.value ?? "openai"];
render();

if (!matchMedia("(prefers-reduced-motion: reduce)").matches) {
  const seen = new IntersectionObserver((entries) => {
    if (!entries.some((entry) => entry.isIntersecting)) return;
    seen.disconnect();
    play();
  }, { threshold: 0.6 });
  seen.observe(board.querySelector(".flow"));
}
