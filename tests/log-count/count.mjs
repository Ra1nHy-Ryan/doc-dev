export function count(text) {
  const totals = { INFO: 0, WARN: 0, ERROR: 0, OTHER: 0 };
  for (const raw of text.split(/\r\n?|\n/)) {
    const line = raw.trim();
    if (!line) continue;
    const level = /^(INFO|WARN|ERROR)(?=\s|$)/i.exec(line);
    totals[level ? level[1].toUpperCase() : 'OTHER']++;
  }
  return totals;
}
