const http = require('http');
const fs = require('fs');
const path = require('path');

const SIGNAL_FILE = path.join(__dirname, 'signal.txt');
const EXPECTED_SIGNAL = 'RESTART';

/**
 * Validates that the signal payload strictly matches the allowed static command.
 * Rejects arbitrary or empty payloads to prevent unintended container restarts.
 */
function isValidRestartSignal(content) {
  return typeof content === 'string' && content.trim() === EXPECTED_SIGNAL;
}

/**
 * Triggers a restart of the vault-agent container via the Docker Unix socket.
 */
function restartVaultAgent(signalFile = SIGNAL_FILE, deps = {}) {
  const _http = deps.http || http;
  const _fs = deps.fs || fs;

  const options = {
    socketPath: '/var/run/docker.sock',
    path: '/v1.41/containers/vault-agent/restart',
    method: 'POST',
  };

  const clearSignal = () => {
    try {
      _fs.writeFileSync(signalFile, '', { mode: 0o600 });
    } catch (clearErr) {
      console.error('[Worker] Failed to clear signal file:', clearErr.message);
    }
  };

  const dockerReq = _http.request(options, (dockerRes) => {
    dockerRes.on('data', () => {});
    dockerRes.on('end', () => {
      if (dockerRes.statusCode >= 200 && dockerRes.statusCode < 300) {
        console.log('[Worker] Vault Agent restarted successfully');
      } else {
        console.warn(`[Worker] Docker API returned status ${dockerRes.statusCode}`);
      }
      clearSignal();
    });
  });

  dockerReq.on('error', (err) => {
    console.error('[Worker] Docker socket connection failed:', err.message);
    clearSignal();
  });

  dockerReq.end();
}

/**
 * Reads and validates the signal file before invoking the container restart.
 */
function processSignalFile(signalFile = SIGNAL_FILE, deps = {}) {
  const _fs = deps.fs || fs;
  const _restart = deps.restartVaultAgent || restartVaultAgent;

  if (!_fs.existsSync(signalFile)) {
    return false;
  }

  let content;
  try {
    content = _fs.readFileSync(signalFile, 'utf8');
  } catch (err) {
    console.error('[Worker] Failed to read signal file:', err.message);
    return false;
  }

  if (!isValidRestartSignal(content)) {
    if (content.trim().length > 0) {
      console.warn('[Worker] Ignoring unrecognized signal payload.');
      try {
        _fs.writeFileSync(signalFile, '', { mode: 0o600 });
      } catch (clearErr) {
        console.error('[Worker] Failed to clear invalid signal file:', clearErr.message);
      }
    }
    return false;
  }

  console.log('[Worker] Valid RESTART signal received, restarting vault-agent...');
  _restart(signalFile, deps);
  return true;
}

if (require.main === module) {
  fs.watchFile(SIGNAL_FILE, { interval: 1000 }, (curr, prev) => {
    if (curr.mtimeMs !== prev.mtimeMs && curr.size > 0) {
      processSignalFile(SIGNAL_FILE);
    }
  });

  console.log('[Worker] Started watching for signals...');
}

module.exports = {
  EXPECTED_SIGNAL,
  isValidRestartSignal,
  processSignalFile,
  restartVaultAgent,
};
