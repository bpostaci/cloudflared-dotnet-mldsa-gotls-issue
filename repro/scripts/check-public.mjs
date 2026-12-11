// Conservative publication check. It reports filenames, never matching secret values.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const problems = [];
const files = [];
const excludedDirs = new Set(['.git', '.work']);
const forbiddenExtensions = /\.(?:pem|key|pfx|p12|crt|cer|pcap|pcapng|log|exe|dll|zip|gz)$/i;
function walk(dir) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    if (excludedDirs.has(entry.name)) continue;
    const full = path.join(dir, entry.name);
    const relative = path.relative(root, full).split(path.sep).join('/');
    if (entry.isSymbolicLink()) { problems.push(`${relative}: symlink requires manual review`); continue; }
    if (entry.isDirectory()) { walk(full); continue; }
    if (!entry.isFile()) { problems.push(`${relative}: unexpected file type`); continue; }
    files.push(relative);
    if (forbiddenExtensions.test(entry.name) || /^\.env(?:\.|$)/.test(entry.name)) {
      problems.push(`${relative}: generated or potentially sensitive artifact`);
    }
    const bytes = fs.readFileSync(full);
    if (bytes.includes(0)) { problems.push(`${relative}: binary data`); continue; }
    const text = bytes.toString('utf8');
    const patterns = [
      ['private-key material', /-----BEGIN (?:[A-Z0-9 ]+ )?PRIVATE KEY-----/],
      ['personal filesystem path', /(?:[A-Z]:[\\/](?:Users|Projects)[\\/]|\/(?:home|Users)\/[^\s/]+)/i],
      ['temporary tunnel hostname', /https:\/\/[a-z0-9-]+\.trycloudflare\.com/i],
      ['email address', /\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}\b/i],
      ['GitHub credential shape', /\b(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})\b/],
      ['JWT shape', /\beyJ[A-Za-z0-9_-]{20,}\.[A-Za-z0-9_-]{20,}\.[A-Za-z0-9_-]{20,}\b/]
    ];
    for (const [label, regex] of patterns) if (regex.test(text)) problems.push(`${relative}: ${label}`);
    for (const match of text.matchAll(/\b(?:\d{1,3}\.){3}\d{1,3}\b/g)) {
      const parts = match[0].split('.').map(Number);
      if (parts.some(n => n > 255)) continue;
      if (parts[0] === 10 || (parts[0] === 192 && parts[1] === 168) ||
          (parts[0] === 172 && parts[1] >= 16 && parts[1] <= 31)) {
        problems.push(`${relative}: private network IPv4 address`);
      }
    }
    if (relative.endsWith('.json')) {
      try { JSON.parse(text); } catch { problems.push(`${relative}: invalid JSON`); }
    }
    if (relative.endsWith('.md')) {
      for (const match of text.matchAll(/\[[^\]]*\]\(([^)]+)\)/g)) {
        const target = match[1].split('#')[0];
        if (!target || /^(?:https?:|mailto:)/.test(target)) continue;
        const resolved = path.resolve(path.dirname(full), target);
        if (!resolved.startsWith(root + path.sep) || !fs.existsSync(resolved)) {
          problems.push(`${relative}: broken or escaping relative link`);
        }
      }
    }
  }
}
walk(root);
if (problems.length) {
  console.error([...new Set(problems)].join('\n'));
  process.exitCode = 1;
} else {
  console.log(`PASS: ${files.length} text files checked; no targeted publication patterns found.`);
  console.log('This is a bounded pattern check, not a guarantee that every possible identifier was found.');
}
