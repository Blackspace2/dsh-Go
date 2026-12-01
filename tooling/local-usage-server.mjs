#!/usr/bin/env node
// The local service for this fork. Two jobs on one port:
//
//   1. the collector: the app posts its anonymous usage reports here (the
//      phone's own LAN address) instead of to the upstream share host, and
//      every body is appended to data/ as one JSON line;
//   2. the update source: `data/update/` is served read-only, so an APK built
//      with DSH_UPDATE_FEED pointing here updates itself over the home Wi-Fi
//      (see tooling/publish-update.sh).
//
//   node tooling/local-usage-server.mjs            # 0.0.0.0:8787
//   HOST=0.0.0.0 PORT=8787 DATA_DIR=./data node tooling/local-usage-server.mjs
//
// The app only counts while this answers GET /health, so stop it to stop
// collection. Nothing here is sent anywhere else, and the files are plain
// text you can read, grep or delete.

import { createServer } from 'node:http';
import { createReadStream } from 'node:fs';
import { appendFile, mkdir, stat } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const dataDir = resolve(process.env.DATA_DIR ?? join(root, 'data'));
const updateDir = join(dataDir, 'update');
const host = process.env.HOST ?? '0.0.0.0';
const port = Number(process.env.PORT ?? 8787);
const maxBody = 16 * 1024;

const routes = {
  '/api/usage/v1': 'usage-v1.jsonl',
  '/api/usage/v4': 'usage-v4.jsonl',
};

const contentTypes = {
  '.json': 'application/json; charset=utf-8',
  '.apk': 'application/vnd.android.package-archive',
};

await mkdir(updateDir, { recursive: true });

function readBody(req) {
  return new Promise((ok, fail) => {
    let size = 0;
    const parts = [];
    req.on('data', (chunk) => {
      size += chunk.length;
      if (size > maxBody) {
        fail(new Error('body too large'));
        req.destroy();
        return;
      }
      parts.push(chunk);
    });
    req.on('end', () => ok(Buffer.concat(parts).toString('utf8')));
    req.on('error', fail);
  });
}

const server = createServer(async (req, res) => {
  const url = new URL(req.url ?? '/', 'http://localhost');
  const file = routes[url.pathname];

  if (url.pathname === '/health') {
    res.writeHead(200, { 'content-type': 'text/plain; charset=utf-8' });
    res.end('ok\n');
    return;
  }

  if (url.pathname.startsWith('/update/')) {
    await serveUpdate(req, res, url.pathname.slice('/update/'.length));
    return;
  }

  if (!file) {
    res.writeHead(404).end();
    return;
  }

  if (req.method !== 'POST') {
    res.writeHead(405, { allow: 'POST' }).end();
    return;
  }

  let report;
  try {
    const text = await readBody(req);
    report = JSON.parse(text);
    if (report === null || typeof report !== 'object' || Array.isArray(report)) throw new Error('not an object');
  } catch (error) {
    console.log(`${new Date().toISOString()} ${url.pathname} refused: ${error.message}`);
    res.writeHead(400).end();
    return;
  }

  const line = JSON.stringify({
    receivedAt: new Date().toISOString(),
    from: req.socket.remoteAddress,
    report,
  });
  try {
    await appendFile(join(dataDir, file), `${line}\n`, 'utf8');
  } catch (error) {
    console.log(`${new Date().toISOString()} ${url.pathname} write failed: ${error.message}`);
    res.writeHead(500).end();
    return;
  }

  const day = typeof report.day === 'string' ? report.day : '';
  const v = report.v ?? '?';
  console.log(`${new Date().toISOString()} ${url.pathname} v=${v} day=${day} ${line.length}B -> ${file}`);
  res.writeHead(204).end();
});

/// Serves data/update/<name> for GET and HEAD, with the byte ranges Android's
/// downloader (and the updater's own resume) asks for. Anything that isn't a
/// plain file name in that directory is a 404.
async function serveUpdate(req, res, name) {
  if (!/^[0-9A-Za-z][0-9A-Za-z._+-]*$/.test(name)) {
    res.writeHead(404).end();
    return;
  }
  const path = join(updateDir, name);
  let info;
  try {
    info = await stat(path);
  } catch {
    res.writeHead(404).end();
    return;
  }
  if (!info.isFile()) {
    res.writeHead(404).end();
    return;
  }

  const ext = name.slice(name.lastIndexOf('.'));
  const headers = {
    'content-type': contentTypes[ext] ?? 'application/octet-stream',
    'accept-ranges': 'bytes',
    'cache-control': 'no-cache',
    'last-modified': info.mtime.toUTCString(),
  };

  let start = 0;
  let end = info.size - 1;
  let status = 200;
  const range = /^bytes=(\d*)-(\d*)$/.exec(req.headers.range ?? '');
  if (range && (range[1] || range[2])) {
    if (range[1]) {
      start = Number(range[1]);
      if (range[2]) end = Math.min(Number(range[2]), info.size - 1);
    } else {
      start = Math.max(info.size - Number(range[2]), 0);
    }
    if (start > end || start >= info.size) {
      res.writeHead(416, { 'content-range': `bytes */${info.size}` }).end();
      return;
    }
    status = 206;
    headers['content-range'] = `bytes ${start}-${end}/${info.size}`;
  }
  headers['content-length'] = end - start + 1;

  if (req.method === 'HEAD') {
    res.writeHead(status, headers).end();
    return;
  }
  if (req.method !== 'GET') {
    res.writeHead(405, { allow: 'GET, HEAD' }).end();
    return;
  }
  console.log(`${new Date().toISOString()} /update/${name} ${status === 206 ? 'partial' : 'full'} ${headers['content-length']}B`);
  res.writeHead(status, headers);
  createReadStream(path, { start, end }).pipe(res);
}

server.listen(port, host, () => {
  console.log(`local service on http://${host}:${port}  (health: /health, updates: /update/, data: ${dataDir})`);
});
