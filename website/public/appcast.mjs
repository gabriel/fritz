// Shared by the Worker's /download route and the home page's version label.
const ARCHIVE_URL = /\/updates\/(Fritz-(\d+\.\d+\.\d+(?:-beta\.[1-9]\d*)?)\.dmg)$/;

function newestDownload(appcast, channel) {
  const items = [];
  for (const [, item] of appcast.matchAll(/<item>([\s\S]*?)<\/item>/g)) {
    const channel = /<sparkle:channel>([^<]*)<\/sparkle:channel>/.exec(item)?.[1] ?? "release";
    const build = Number(/<sparkle:version>(\d+)<\/sparkle:version>/.exec(item)?.[1]);
    const enclosure = /<enclosure\b[^>]*>/.exec(item)?.[0] ?? "";
    const url = /\surl="([^"]+)"/.exec(enclosure)?.[1] ?? "";
    const archive = ARCHIVE_URL.exec(url);
    if (archive && Number.isSafeInteger(build)) {
      const length = Number(/\slength="(\d+)"/.exec(enclosure)?.[1]);
      const bytes = Number.isSafeInteger(length) && length > 0 ? length : null;
      items.push({ channel, build, filename: archive[1], version: archive[2], bytes });
    }
  }
  const [newest] = items.filter((item) => item.channel === channel).sort((a, b) => b.build - a.build);
  return newest ?? null;
}

// Returns the newest Release update, or the newest Beta while no Release exists.
export function latestDownload(appcast) {
  return newestDownload(appcast, "release") ?? newestDownload(appcast, "beta");
}

// Orchestration first ships in 0.1.27. Returns the Beta to offer until a Release includes it.
export function orchestrationBeta(appcast) {
  const includesIt = (item) => item?.version.localeCompare("0.1.27", "en", { numeric: true }) >= 0;
  const release = newestDownload(appcast, "release");
  const beta = newestDownload(appcast, "beta");
  return release && !includesIt(release) && includesIt(beta) ? beta : null;
}
