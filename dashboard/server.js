const http = require('http');
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { getCertDetails } = require('./lib/cert_manager');

const PORT = process.env.PORT || 8080;
const CERT_PATH = process.env.CERT_PATH || path.join(__dirname, 'certs', 'test.example.com.crt');
const HSM_ROOT_DIR = process.env.HSM_ROOT_DIR || path.join(__dirname, 'hsm-root');
const HSM_BRIDGE_URL_FILE = process.env.HSM_BRIDGE_URL_FILE || path.join(__dirname, 'bridge', 'bridge-url');
const HSM_BRIDGE_TOKEN_FILE = process.env.HSM_BRIDGE_TOKEN_FILE || path.join(__dirname, 'bridge', 'bridge-token');
const VAULT_ADDR = process.env.VAULT_ADDR || '';
const PKI_ROOT_MODE = process.env.PKI_ROOT_MODE || '';
const SIGNAL_FILE = path.join(__dirname, 'signal.txt');
const MAX_SSE_CLIENTS = 50;
const ALLOWED_CONTROL_ACTIONS = new Set([
  'stop-leaf',
  'start-leaf',
  'rotate-leaf',
  'stop-intermediate',
  'start-intermediate',
  'resume-hsm',
  'hsm-key-change',
]);

// Never fall back to a hardcoded static credential (CWE-798)
const API_KEY = process.env.DASHBOARD_API_KEY || crypto.randomBytes(32).toString('hex');
const SESSION_COOKIE_NAME = 'vaultpki_session';
const SESSION_TOKEN = crypto.randomBytes(32).toString('hex');

const PUBLIC_DIR = path.resolve(__dirname, 'public');

const ALLOWED_ORIGINS = [
  `http://localhost:${PORT}`,
  `http://127.0.0.1:${PORT}`,
  'http://localhost',
  'http://127.0.0.1',
];

const SECURITY_HEADERS = {
  'X-Content-Type-Options': 'nosniff',
  'X-Frame-Options': 'DENY',
  'Referrer-Policy': 'no-referrer',
  'Permissions-Policy': 'geolocation=(), microphone=(), camera=()',
  'Content-Security-Policy': [
    "default-src 'self'",
    "script-src 'self'",
    "style-src 'self' 'unsafe-inline' https://fonts.googleapis.com",
    "font-src 'self' https://fonts.gstatic.com",
    "connect-src 'self'",
    "img-src 'self' data:",
    "frame-ancestors 'none'",
  ].join('; '),
};

let rotationHistory = [];
let lastSerial = null;
let sseClients = [];

/**
 * Constant-time string comparison to mitigate timing attacks (CWE-208).
 */
function safeCompare(a, b) {
  if (typeof a !== 'string' || typeof b !== 'string' || a.length === 0 || b.length === 0) {
    return false;
  }
  const bufA = Buffer.from(a, 'utf8');
  const bufB = Buffer.from(b, 'utf8');
  if (bufA.length !== bufB.length) {
    return false;
  }
  return crypto.timingSafeEqual(bufA, bufB);
}

/**
 * Parses Cookie header into a key/value map.
 */
function parseCookies(cookieHeader) {
  const cookies = Object.create(null);
  if (!cookieHeader || typeof cookieHeader !== 'string') {
    return cookies;
  }
  for (const part of cookieHeader.split(';')) {
    const idx = part.indexOf('=');
    if (idx > 0) {
      const key = part.slice(0, idx).trim();
      const val = part.slice(idx + 1).trim();
      if (key) {
        cookies[key] = val;
      }
    }
  }
  return cookies;
}

/**
 * Verifies API key (Bearer / X-API-KEY) or same-origin HttpOnly session cookie.
 * State-changing requests authenticated via cookie also require X-Requested-With header.
 */
function isAuthorized(req, options = {}) {
  const apiKey = options.apiKey !== undefined ? options.apiKey : API_KEY;
  const sessionToken = options.sessionToken !== undefined ? options.sessionToken : SESSION_TOKEN;
  const requireCsrfHeader = Boolean(options.requireCsrfHeader);

  if (!apiKey) {
    return false;
  }

  const headers = req.headers || {};
  const authHeader = headers['authorization'];
  const xApiKey = headers['x-api-key'];

  if (typeof authHeader === 'string' && authHeader.startsWith('Bearer ')) {
    if (safeCompare(authHeader.slice(7), apiKey)) {
      return true;
    }
  }

  if (typeof xApiKey === 'string' && safeCompare(xApiKey, apiKey)) {
    return true;
  }

  const cookies = parseCookies(headers['cookie']);
  if (cookies[SESSION_COOKIE_NAME] && safeCompare(cookies[SESSION_COOKIE_NAME], sessionToken)) {
    if (requireCsrfHeader) {
      return headers['x-requested-with'] === 'VaultPKI-Dashboard';
    }
    return true;
  }

  return false;
}

/**
 * Safely resolves a request pathname inside the public directory (CWE-22).
 * Returns null if the resolved path escapes safeBase or contains null bytes.
 */
function resolveStaticPath(requestPathname, safeBase = PUBLIC_DIR) {
  let decoded;
  try {
    decoded = decodeURIComponent(requestPathname);
  } catch {
    return null;
  }
  if (decoded.includes('\0')) {
    return null;
  }
  const targetPath = decoded === '/' ? 'index.html' : (decoded.startsWith('/') ? decoded.slice(1) : decoded);
  const resolvedBase = path.resolve(safeBase);
  const filePath = path.resolve(resolvedBase, targetPath);

  if (filePath !== resolvedBase && !filePath.startsWith(resolvedBase + path.sep)) {
    return null;
  }
  return filePath;
}

function applySecurityHeaders(res) {
  for (const [header, value] of Object.entries(SECURITY_HEADERS)) {
    res.setHeader(header, value);
  }
}

// Initialize history
function initTracker() {
  const certs = getCertDetails(CERT_PATH);
  if (certs && certs.length > 0) {
    lastSerial = certs[0].serialNumber;
    rotationHistory.push({
      timestamp: new Date().toISOString(),
      serialNumber: lastSerial,
      validFrom: certs[0].validFrom,
      validTo: certs[0].validTo,
    });
  }
}

/**
 * Reads non-secret HSM metadata / status from ./hsm-root and probes whether
 * Vault exposes an internal pki/ Root CA mount (unauthenticated GET /v1/pki/cert/ca).
 */
async function getRootKeyStatus(options = {}) {
  const hsmRootDir = options.hsmRootDir || HSM_ROOT_DIR;
  const vaultAddr = options.vaultAddr !== undefined ? options.vaultAddr : VAULT_ADDR;
  const configuredMode = options.pkiRootMode !== undefined ? options.pkiRootMode : PKI_ROOT_MODE;

  let hsmMeta = {};
  const metaPath = path.join(hsmRootDir, 'hsm-metadata.env');
  try {
    if (fs.existsSync(metaPath)) {
      const raw = fs.readFileSync(metaPath, 'utf8');
      for (const line of raw.split(/\r?\n/)) {
        const idx = line.indexOf('=');
        if (idx > 0) {
          const k = line.slice(0, idx).trim();
          const v = line.slice(idx + 1).trim();
          if (['HSM_KEY_LABEL', 'HSM_TOKEN_LABEL', 'HSM_TOKEN_SERIAL'].includes(k)) {
            hsmMeta[k] = v;
          }
        }
      }
    }
  } catch {
    // Ignore unreadable metadata
  }

  let statusFile = null;
  const statusPath = path.join(hsmRootDir, 'hsm-status.json');
  try {
    if (fs.existsSync(statusPath)) {
      statusFile = JSON.parse(fs.readFileSync(statusPath, 'utf8'));
    }
  } catch {
    statusFile = null;
  }

  let vaultHasInternalRoot = null;
  if (vaultAddr) {
    try {
      const controller = new AbortController();
      const timeout = setTimeout(() => controller.abort(), 1500);
      const resp = await fetch(`${vaultAddr.replace(/\/$/, '')}/v1/pki/cert/ca`, {
        method: 'GET',
        signal: controller.signal,
      });
      clearTimeout(timeout);
      vaultHasInternalRoot = resp.status === 200;
    } catch {
      vaultHasInternalRoot = null;
    }
  }

  const isExternalHsm =
    vaultHasInternalRoot === false ||
    configuredMode === 'external-hsm' ||
    (vaultHasInternalRoot === null && (Boolean(hsmMeta.HSM_KEY_LABEL) || Boolean(statusFile)));

  if (isExternalHsm) {
    const hsmInserted = Boolean(statusFile && statusFile.hsmInserted === true);
    const hsmOnline = Boolean(statusFile && (statusFile.hsmOnline === true || statusFile.hsmInserted === true));
    const keyLabel = hsmMeta.HSM_KEY_LABEL || (statusFile && statusFile.keyLabel) || null;
    const tokenSerial = hsmMeta.HSM_TOKEN_SERIAL || (statusFile && statusFile.tokenSerial) || null;
    return {
      mode: 'external-hsm',
      online: hsmOnline,
      hsmInserted,
      availableToVault: false,
      label: hsmInserted
        ? 'HSM Root Key: ONLINE (Token Inserted)'
        : (hsmOnline ? 'HSM Root Key: ONLINE' : 'HSM Root Key: OFFLINE'),
      detail: hsmOnline
        ? `Identiv HSM detected (${keyLabel || 'SmartCard-HSM'}${tokenSerial ? `, S/N ${tokenSerial}` : ''}). Ready for ceremony; unplug when done.`
        : `Offline / Air-Gapped (${keyLabel || 'External HSM'}). Vault holds pki_int/ only and cannot reissue Root CA.`,
      hsmKeyLabel: keyLabel,
      hsmTokenSerial: tokenSerial,
      readerName: (statusFile && statusFile.readerName) || null,
      keyLabels: (statusFile && Array.isArray(statusFile.keyLabels)) ? statusFile.keyLabels : [],
      pinTriesLeft: (statusFile && typeof statusFile.pinTriesLeft === 'number') ? statusFile.pinTriesLeft : null,
      checkedAt: new Date().toISOString(),
    };
  }

  return {
    mode: 'internal',
    online: true,
    availableToVault: true,
    label: 'Root Key: ONLINE (Vault Internal)',
    detail: 'Root CA private key is active inside Vault (pki/ mount). Run with --hsm for offline hardware Root CA.',
    hsmKeyLabel: null,
    hsmTokenSerial: null,
    checkedAt: new Date().toISOString(),
  };
}

function readBridgeToken(tokenFile = HSM_BRIDGE_TOKEN_FILE) {
  if (process.env.HSM_BRIDGE_TOKEN) {
    return process.env.HSM_BRIDGE_TOKEN.trim();
  }
  try {
    if (fs.existsSync(tokenFile)) {
      return fs.readFileSync(tokenFile, 'utf8').trim();
    }
  } catch {
    // Ignore unreadable token file
  }
  return '';
}

function readBridgeUrl(urlFile = HSM_BRIDGE_URL_FILE) {
  if (process.env.HSM_BRIDGE_URL) {
    return process.env.HSM_BRIDGE_URL.trim();
  }
  try {
    if (fs.existsSync(urlFile)) {
      return fs.readFileSync(urlFile, 'utf8').trim();
    }
  } catch {
    // Ignore unreadable URL file
  }
  return '';
}

function callHsmBridge(method, bridgePath, bodyObj = null, options = {}) {
  const baseUrl = options.bridgeUrl || readBridgeUrl(options.bridgeUrlFile);
  const token = options.bridgeToken || readBridgeToken(options.bridgeTokenFile);

  return new Promise((resolve, reject) => {
    if (!baseUrl) {
      return reject(Object.assign(new Error('Host HSM Bridge not running'), { code: 'ENOENT' }));
    }
    let parsed;
    try {
      parsed = new URL(bridgePath, baseUrl);
    } catch (err) {
      return reject(err);
    }

    const payload = bodyObj ? JSON.stringify(bodyObj) : null;
    const headers = { 'X-Bridge-Token': token };
    if (payload) {
      headers['Content-Type'] = 'application/json';
      headers['Content-Length'] = Buffer.byteLength(payload);
    }

    const req = http.request(
      {
        hostname: parsed.hostname,
        port: parsed.port || 80,
        path: parsed.pathname + parsed.search,
        method,
        headers,
        timeout: 8000,
      },
      (resp) => {
        let chunks = '';
        resp.on('data', (d) => {
          chunks += d;
        });
        resp.on('end', () => {
          try {
            resolve({ statusCode: resp.statusCode || 200, data: JSON.parse(chunks || '{}') });
          } catch {
            resolve({ statusCode: resp.statusCode || 500, data: { success: false, error: 'Invalid bridge response' } });
          }
        });
      }
    );

    req.on('timeout', () => {
      req.destroy(new Error('Bridge request timed out'));
    });
    req.on('error', reject);
    if (payload) {
      req.write(payload);
    }
    req.end();
  });
}

function readJsonBody(req, maxBytes = 8192) {
  return new Promise((resolve, reject) => {
    let total = 0;
    let body = '';
    req.on('data', (chunk) => {
      total += chunk.length;
      if (total > maxBytes) {
        reject(new Error('Payload too large'));
        req.destroy();
        return;
      }
      body += chunk.toString('utf8');
    });
    req.on('end', () => {
      try {
        resolve(body ? JSON.parse(body) : {});
      } catch {
        reject(new Error('Invalid JSON'));
      }
    });
    req.on('error', reject);
  });
}

function createAppServer(options = {}) {
  const port = options.port || PORT;
  const certPath = options.certPath || CERT_PATH;
  const signalFile = options.signalFile || SIGNAL_FILE;
  const apiKey = options.apiKey !== undefined ? options.apiKey : API_KEY;
  const sessionToken = options.sessionToken !== undefined ? options.sessionToken : SESSION_TOKEN;
  const allowedOrigins = options.allowedOrigins || [
    `http://localhost:${port}`,
    `http://127.0.0.1:${port}`,
    'http://localhost',
    'http://127.0.0.1',
  ];

  return http.createServer((req, res) => {
    applySecurityHeaders(res);

    const matchedOrigin = allowedOrigins.find(allowed => allowed === req.headers.origin);
    if (matchedOrigin) {
      res.setHeader('Access-Control-Allow-Origin', matchedOrigin);
      res.setHeader('Vary', 'Origin');
    }
    res.setHeader('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
    res.setHeader('Access-Control-Allow-Headers', 'Content-Type, Authorization, X-API-KEY, X-Requested-With');

    if (req.method === 'OPTIONS') {
      res.writeHead(204);
      res.end();
      return;
    }

    let pathname;
    try {
      pathname = new URL(req.url, 'http://localhost').pathname;
    } catch {
      res.writeHead(400, { 'Content-Type': 'text/plain' });
      res.end('Bad Request');
      return;
    }

    // API Rotate Endpoint - signals the worker
    if (pathname === '/api/rotate' && req.method === 'POST') {
      if (!isAuthorized(req, { apiKey, sessionToken, requireCsrfHeader: true })) {
        res.writeHead(401, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ success: false, error: 'Unauthorized' }));
        return;
      }
      try {
        fs.writeFileSync(signalFile, 'RESTART', { mode: 0o600 });
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ success: true, message: 'Restart signal sent to worker' }));
      } catch (err) {
        console.error('[Dashboard Backend] Failed to write signal file:', err);
        res.writeHead(500, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ success: false, error: 'Failed to signal worker' }));
      }
      return;
    }

    // API Status Endpoint
    if (pathname === '/api/status' && req.method === 'GET') {
      if (!isAuthorized(req, { apiKey, sessionToken })) {
        res.writeHead(401, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ success: false, error: 'Unauthorized' }));
        return;
      }
      const certs = getCertDetails(certPath);
      rotationHistory.sort((a, b) => new Date(b.timestamp) - new Date(a.timestamp));
      getRootKeyStatus(options).then((rootKeyStatus) => {
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({
          certs: certs || [],
          history: rotationHistory,
          rootKeyStatus,
          systemTime: new Date().toISOString(),
        }));
      }).catch(() => {
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({
          certs: certs || [],
          history: rotationHistory,
          rootKeyStatus: null,
          systemTime: new Date().toISOString(),
        }));
      });
      return;
    }

    // API Control Panel State Endpoint (proxies to host HSM & lifecycle bridge)
    if (pathname === '/api/control/state' && req.method === 'GET') {
      if (!isAuthorized(req, { apiKey, sessionToken })) {
        res.writeHead(401, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ success: false, error: 'Unauthorized' }));
        return;
      }
      callHsmBridge('GET', '/bridge/state', null, options)
        .then(({ statusCode, data }) => {
          res.writeHead(statusCode, { 'Content-Type': 'application/json' });
          res.end(JSON.stringify(data));
        })
        .catch(() => {
          res.writeHead(200, { 'Content-Type': 'application/json' });
          res.end(JSON.stringify({
            bridgeAvailable: false,
            hsm: null,
            containers: null,
            job: null,
            checkedAt: new Date().toISOString(),
          }));
        });
      return;
    }

    // API Control Panel Action Endpoint (allowlisted actions only; PIN never logged)
    if (pathname === '/api/control/action' && req.method === 'POST') {
      if (!isAuthorized(req, { apiKey, sessionToken, requireCsrfHeader: true })) {
        res.writeHead(401, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ success: false, error: 'Unauthorized' }));
        return;
      }
      readJsonBody(req, 8192)
        .then((body) => {
          const action = typeof body.action === 'string' ? body.action.trim() : '';
          if (!ALLOWED_CONTROL_ACTIONS.has(action)) {
            res.writeHead(400, { 'Content-Type': 'application/json' });
            res.end(JSON.stringify({ success: false, error: `Unsupported action: ${action}` }));
            return null;
          }
          return callHsmBridge('POST', '/bridge/action', body, options);
        })
        .then((result) => {
          if (!result) return;
          res.writeHead(result.statusCode, { 'Content-Type': 'application/json' });
          res.end(JSON.stringify(result.data));
        })
        .catch((err) => {
          const code = err && err.code === 'ENOENT' ? 503 : 400;
          res.writeHead(code, { 'Content-Type': 'application/json' });
          res.end(JSON.stringify({
            success: false,
            error: code === 503
              ? 'Host HSM & Lifecycle Bridge is not running. Start via ./run_demo.sh.'
              : (err && err.message) || 'Invalid request',
          }));
        });
      return;
    }

    // API HSM / Root Key Status Endpoint
    if (pathname === '/api/hsm-status' && req.method === 'GET') {
      if (!isAuthorized(req, { apiKey, sessionToken })) {
        res.writeHead(401, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ success: false, error: 'Unauthorized' }));
        return;
      }
      getRootKeyStatus(options).then((rootKeyStatus) => {
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify(rootKeyStatus));
      }).catch(() => {
        res.writeHead(500, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ success: false, error: 'Failed to check Root Key / HSM status' }));
      });
      return;
    }

    // SSE Stream Endpoint
    if (pathname === '/api/stream' && req.method === 'GET') {
      if (!isAuthorized(req, { apiKey, sessionToken })) {
        res.writeHead(401, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ success: false, error: 'Unauthorized' }));
        return;
      }
      if (sseClients.length >= MAX_SSE_CLIENTS) {
        res.writeHead(429, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ success: false, error: 'Too many active stream connections' }));
        return;
      }
      res.writeHead(200, {
        'Content-Type': 'text/event-stream',
        'Cache-Control': 'no-cache',
        'Connection': 'keep-alive',
      });
      res.write('\n');
      sseClients.push(res);

      req.on('close', () => {
        sseClients = sseClients.filter(c => c !== res);
      });
      return;
    }

    // Only allow GET/HEAD for static assets
    if (req.method !== 'GET' && req.method !== 'HEAD') {
      res.writeHead(405, { 'Content-Type': 'text/plain' });
      res.end('Method Not Allowed');
      return;
    }

    // Serve Static Frontend Files
    const filePath = resolveStaticPath(pathname, PUBLIC_DIR);
    if (!filePath) {
      res.writeHead(403, { 'Content-Type': 'text/plain' });
      res.end('Forbidden');
      return;
    }

    const ext = path.extname(filePath);
    let contentType = 'text/html; charset=utf-8';
    if (ext === '.css') contentType = 'text/css; charset=utf-8';
    else if (ext === '.js') contentType = 'application/javascript; charset=utf-8';
    else if (ext === '.json') contentType = 'application/json; charset=utf-8';
    else if (ext === '.svg') contentType = 'image/svg+xml';
    else if (ext === '.png') contentType = 'image/png';

    fs.readFile(filePath, (err, content) => {
      if (err) {
        if (err.code === 'ENOENT' || err.code === 'EISDIR') {
          res.writeHead(404, { 'Content-Type': 'text/plain' });
          res.end('Not Found');
        } else {
          res.writeHead(500, { 'Content-Type': 'text/plain' });
          res.end('Internal Server Error');
        }
      } else {
        const headers = { 'Content-Type': contentType };
        if (pathname === '/' || pathname === '/index.html') {
          headers['Set-Cookie'] = `${SESSION_COOKIE_NAME}=${sessionToken}; HttpOnly; SameSite=Strict; Path=/`;
        }
        res.writeHead(200, headers);
        res.end(req.method === 'HEAD' ? undefined : content);
      }
    });
  });
}

function startCertWatcher() {
  const certDir = path.dirname(CERT_PATH);
  if (!fs.existsSync(certDir)) {
    fs.mkdirSync(certDir, { recursive: true });
  }

  return fs.watch(certDir, (eventType, filename) => {
    if (filename === path.basename(CERT_PATH)) {
      setTimeout(() => {
        const certs = getCertDetails(CERT_PATH);
        if (certs && certs.length > 0) {
          const leaf = certs[0];
          if (leaf.serialNumber !== lastSerial) {
            lastSerial = leaf.serialNumber;
            const entry = {
              timestamp: new Date().toISOString(),
              serialNumber: lastSerial,
              validFrom: leaf.validFrom,
              validTo: leaf.validTo,
            };
            rotationHistory.unshift(entry);
            if (rotationHistory.length > 50) {
              rotationHistory.pop();
            }

            const data = JSON.stringify({ type: 'rotation', certs, history: rotationHistory });
            sseClients.forEach(client => {
              client.write(`data: ${data}\n\n`);
            });
            console.log(`[Dashboard Backend] Certificate rotated! New Serial: ${lastSerial}`);
          }
        }
      }, 100);
    }
  });
}

function startHsmStatusWatcher() {
  const statusPath = path.join(HSM_ROOT_DIR, 'hsm-status.json');
  let lastRaw = '';
  try {
    if (fs.existsSync(statusPath)) {
      lastRaw = fs.readFileSync(statusPath, 'utf8');
    }
  } catch {
    // Ignore
  }

  fs.watchFile(statusPath, { interval: 1500 }, () => {
    try {
      const raw = fs.existsSync(statusPath) ? fs.readFileSync(statusPath, 'utf8') : '';
      if (raw !== lastRaw) {
        lastRaw = raw;
        getRootKeyStatus().then((rootKeyStatus) => {
          const payload = JSON.stringify({ type: 'hsm-status', rootKeyStatus });
          sseClients.forEach((client) => {
            client.write(`data: ${payload}\n\n`);
          });
        }).catch(() => {});
      }
    } catch {
      // Ignore transient read errors
    }
  });
}

if (require.main === module) {
  initTracker();
  startCertWatcher();
  startHsmStatusWatcher();
  const server = createAppServer();
  server.listen(PORT, '0.0.0.0', () => {
    console.log(`[Dashboard Backend] Running on http://0.0.0.0:${PORT}`);
    console.log(`[Dashboard Backend] Monitoring path: ${CERT_PATH}`);
    if (!process.env.DASHBOARD_API_KEY) {
      console.log('[Dashboard Backend] Ephemeral API key generated for this session (set DASHBOARD_API_KEY to configure explicitly).');
    }
  });
}

module.exports = {
  safeCompare,
  parseCookies,
  isAuthorized,
  resolveStaticPath,
  getRootKeyStatus,
  createAppServer,
  SECURITY_HEADERS,
  ALLOWED_ORIGINS,
  ALLOWED_CONTROL_ACTIONS,
  SESSION_COOKIE_NAME,
};
