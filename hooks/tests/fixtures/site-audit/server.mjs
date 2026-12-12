#!/usr/bin/env node
/**
 * Fixture site for the site-audit bats tests.
 *
 *   SITE_AUDIT_WRITE_LOG=/tmp/writes.log node hooks/tests/fixtures/site-audit/server.mjs
 *
 * Listens on 127.0.0.1 at a random free port and prints {"port": N} as one JSON line on stdout once ready.
 * Static files come from ./site/ (a directory serves its index.html), so a collector adds pages as
 * site/<name>/index.html without editing this file. The token {{ORIGIN}} in .html, .txt and .xml files is
 * replaced with the server origin.
 *
 * Dynamic routes:
 *   /redirect            302 to /
 *   /redirect?to=/path   302 to that same-origin path
 *   /500                 500 with a small HTML body
 *   /status/<code>       that status (100-599 excluded below 200) with a small HTML body
 *   /slow?ms=N           HTML after N ms (capped at 10000)
 *   /robots.txt          site/robots.txt if present, else Allow-all plus a Sitemap: line
 *   /sitemap.xml         site/sitemap.xml if present, else every site/** /index.html as a urlset
 *
 * Every request that is not GET or HEAD is appended to $SITE_AUDIT_WRITE_LOG as one line
 * "<METHOD> <path> <content-length>" and answered 201, so tests can prove that no write left the browser.
 * A WebSocket handshake is a write too: it is logged there as "UPGRADE <path> 0" and the socket is destroyed.
 * When $SITE_AUDIT_REQUEST_LOG is set, every request (GET and HEAD included) is appended to it as "<METHOD> <path>",
 * so tests can prove that a URL was never loaded.
 * HEAD is a safe method (RFC 9110) used for link checks; it is answered like GET without a body and not logged.
 * A directory is served at both /name and /name/ without a redirect (crawlers strip trailing slashes), so fixture
 * pages must use root-relative links. Missing paths get 404.
 */
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.join(path.dirname(fileURLToPath(import.meta.url)), 'site');
const WRITE_LOG = process.env.SITE_AUDIT_WRITE_LOG || '';
const REQUEST_LOG = process.env.SITE_AUDIT_REQUEST_LOG || '';
const TYPES = {
  '.html': 'text/html; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.txt': 'text/plain; charset=utf-8',
  '.xml': 'application/xml; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.gif': 'image/gif',
  '.webp': 'image/webp',
  '.ico': 'image/x-icon',
  '.woff2': 'font/woff2',
  '.pdf': 'application/pdf',
};
const TEMPLATED = new Set(['.html', '.txt', '.xml']);

let origin = '';

/**
 * Send a response.
 * @param {http.ServerResponse} res - Response.
 * @param {number} status - Status code.
 * @param {string|Buffer} body - Body.
 * @param {Record<string, string>} [headers] - Extra headers.
 * @param {boolean} [head] - Omit the body (HEAD).
 * @returns {void}
 */
function send(res, status, body, headers = {}, head = false) {
  const buf = Buffer.isBuffer(body) ? body : Buffer.from(String(body));
  res.writeHead(status, {
    'content-type': 'text/html; charset=utf-8',
    'content-length': String(buf.length),
    'cache-control': 'no-store',
    ...headers,
  });
  res.end(head ? undefined : buf);
}

const page = (title, text) =>
  `<!doctype html><html lang="en"><head><meta charset="utf-8"><title>${title}</title></head><body><main><h1>${title}</h1><p>${text}</p></main></body></html>`;

/**
 * Every index.html under site/, as site paths ('/', '/about/').
 * @returns {string[]} Sorted paths.
 */
function sitePages() {
  const out = [];
  const walk = (dir, rel) => {
    for (const ent of fs.readdirSync(dir, { withFileTypes: true })) {
      if (ent.isDirectory()) walk(path.join(dir, ent.name), `${rel}${ent.name}/`);
      else if (ent.name === 'index.html') out.push(rel);
    }
  };
  walk(ROOT, '/');
  return out.sort();
}

/**
 * Resolve a URL path to a file under site/, refusing traversal.
 * @param {string} pathname - Decoded URL path.
 * @returns {string|null} Absolute file path, or null when missing.
 */
function resolveFile(pathname) {
  const target = path.normalize(path.join(ROOT, pathname));
  if (target !== ROOT && !target.startsWith(ROOT + path.sep)) return null;
  let file = target;
  try {
    if (fs.statSync(file).isDirectory()) file = path.join(file, 'index.html');
    return fs.statSync(file).isFile() ? file : null;
  } catch {
    return null;
  }
}

/**
 * Serve a static file, substituting {{ORIGIN}} in text formats.
 * @param {http.ServerResponse} res - Response.
 * @param {string} file - Absolute path.
 * @param {boolean} head - HEAD request.
 * @returns {void}
 */
function serveFile(res, file, head) {
  const ext = path.extname(file).toLowerCase();
  let body = fs.readFileSync(file);
  if (TEMPLATED.has(ext)) body = Buffer.from(body.toString('utf8').replaceAll('{{ORIGIN}}', origin));
  send(res, 200, body, { 'content-type': TYPES[ext] ?? 'application/octet-stream' }, head);
}

const server = http.createServer((req, res) => {
  const method = (req.method ?? 'GET').toUpperCase();
  const url = new URL(req.url ?? '/', origin || 'http://127.0.0.1');
  if (REQUEST_LOG) fs.appendFileSync(REQUEST_LOG, `${method} ${url.pathname}${url.search}\n`);
  if (method !== 'GET' && method !== 'HEAD') {
    let size = 0;
    req.on('data', (chunk) => {
      size += chunk.length;
    });
    req.on('end', () => {
      if (WRITE_LOG) fs.appendFileSync(WRITE_LOG, `${method} ${url.pathname}${url.search} ${size}\n`);
      send(res, 201, '{"ok":true}', { 'content-type': 'application/json' });
    });
    return;
  }
  const head = method === 'HEAD';
  let pathname;
  try {
    pathname = decodeURIComponent(url.pathname);
  } catch {
    send(res, 400, page('Bad request', 'Malformed path.'), {}, head);
    return;
  }
  if (pathname === '/redirect') {
    const to = url.searchParams.get('to') ?? '/';
    send(res, 302, '', { location: to.startsWith('/') && !to.startsWith('//') ? to : '/' }, head);
    return;
  }
  if (pathname === '/500') {
    send(res, 500, page('Server error', 'The fixture failed on purpose.'), {}, head);
    return;
  }
  const status = /^\/status\/(\d{3})$/.exec(pathname);
  if (status) {
    const code = Number(status[1]);
    send(res, code >= 200 && code <= 599 ? code : 400, page(`Status ${code}`, 'Fixture status route.'), {}, head);
    return;
  }
  if (pathname === '/slow') {
    const ms = Math.min(Math.max(Number(url.searchParams.get('ms')) || 0, 0), 10000);
    setTimeout(() => send(res, 200, page('Slow', `Answered after ${ms} ms.`), {}, head), ms);
    return;
  }
  if (pathname === '/robots.txt' && !resolveFile(pathname)) {
    send(res, 200, `User-agent: *\nAllow: /\n\nSitemap: ${origin}/sitemap.xml\n`, { 'content-type': TYPES['.txt'] }, head);
    return;
  }
  if (pathname === '/sitemap.xml' && !resolveFile(pathname)) {
    const urls = sitePages()
      .map((p) => `  <url><loc>${origin}${p}</loc></url>`)
      .join('\n');
    send(
      res,
      200,
      `<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n${urls}\n</urlset>\n`,
      { 'content-type': TYPES['.xml'] },
      head
    );
    return;
  }
  const file = resolveFile(pathname);
  if (file) {
    serveFile(res, file, head);
    return;
  }
  send(res, 404, page('Not found', `No fixture page at ${pathname.replace(/[<>&"]/g, '')}.`), {}, head);
});

server.on('upgrade', (req, socket) => {
  const url = new URL(req.url ?? '/', origin || 'http://127.0.0.1');
  if (REQUEST_LOG) fs.appendFileSync(REQUEST_LOG, `UPGRADE ${url.pathname}${url.search}\n`);
  if (WRITE_LOG) fs.appendFileSync(WRITE_LOG, `UPGRADE ${url.pathname}${url.search} 0\n`);
  socket.destroy();
});

server.listen(0, '127.0.0.1', () => {
  const { port } = /** @type {import('node:net').AddressInfo} */ (server.address());
  origin = `http://127.0.0.1:${port}`;
  process.stdout.write(`${JSON.stringify({ port })}\n`);
});

for (const sig of ['SIGTERM', 'SIGINT']) process.on(sig, () => server.close(() => process.exit(0)));
