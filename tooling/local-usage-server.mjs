#!/usr/bin/env node
// The collector for this fork: the app posts its anonymous usage reports here
// (the phone's own LAN address) instead of to the upstream share host, and
// every body is appended to data/ as one JSON line.
//
//   node tooling/local-usage-server.mjs            # 0.0.0.0:8787
//   HOST=0.0.0.0 PORT=8787 DATA_DIR=./data node tooling/local-usage-server.mjs
//
// The app only counts while this answers GET /health, so stop it to stop
// collection. Nothing here is sent anywhere else, and the files are plain
// text you can read, grep or delete.

import { createServer } from 'node:http';
import { appendFile, mkdir } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const dataDir = resolve(process.env.DATA_DIR ?? join(root, 'data'));
const host = process.env.HOST ?? '0.0.0.0';
const port = Number(process.env.PORT ?? 8787);
const maxBody = 16 * 1024;

const routes = {
  '/api/usage/v1': 'usage-v1.jsonl',
  '/api/usage/v4': 'usage-v4.jsonl',
};

await mkdir(dataDir, { recursive: true });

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

server.listen(port, host, () => {
  console.log(`usage collector on http://${host}:${port}  (health: /health, data: ${dataDir})`);
});
