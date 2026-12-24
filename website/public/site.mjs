import { latestDownload, orchestrationBeta } from "/appcast.mjs";

const formatSize = (bytes) => `${(bytes / 1_000_000).toFixed(1)} MB`;

async function showDefaultDownload() {
  const labels = document.querySelectorAll("[data-version]");
  if (!labels.length) return;
  const response = await fetch("/appcast.xml", { cache: "no-store" });
  if (!response.ok) return;
  const appcast = await response.text();
  const beta = orchestrationBeta(appcast);
  for (const note of document.querySelectorAll("[data-beta]")) {
    if (!beta) continue;
    note.querySelector("a").href = `/updates/${beta.filename}`;
    note.querySelector("a").textContent = `Download ${beta.version}`;
    note.hidden = false;
  }
  const latest = latestDownload(appcast);
  if (latest) {
    const channel = latest.channel === "release" ? "" : ` ${latest.channel}`;
    const size = latest.bytes ? ` · ${formatSize(latest.bytes)}` : "";
    for (const element of labels) {
      element.textContent = `Version ${latest.version}${channel}${size} · Requires macOS 15 or later.`;
    }
    for (const link of document.querySelectorAll("[data-download]")) {
      link.href = `/updates/${latest.filename}`;
    }
  }
}

async function showChromiumDownload() {
  const download = document.querySelector("[data-chromium-download]");
  const label = document.querySelector("[data-chromium-version]");
  if (!download || !label) return;
  const response = await fetch("/chromium-download.json", { cache: "no-store" });
  if (!response.ok) return;
  const { version, archive, bytes } = await response.json();
  download.href = archive;
  label.textContent = `Version ${version} · ${formatSize(bytes)} · Requires macOS 15 or later.`;
  download.hidden = false;
}

// Keep the default download and source build links available if metadata is offline.
await Promise.allSettled([showDefaultDownload(), showChromiumDownload()]);
