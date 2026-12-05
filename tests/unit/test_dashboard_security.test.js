import { describe, it, expect, vi, beforeAll, afterAll } from 'vitest';
import path from 'path';
import os from 'os';
import fs from 'fs';
import * as serverMod from '../../dashboard/server';
import * as workerMod from '../../dashboard/worker';

describe('Dashboard Security Controls', () => {
  describe('safeCompare', () => {
    it('returns true for identical non-empty strings', () => {
      expect(serverMod.safeCompare('secret-token-123', 'secret-token-123')).toBe(true);
    });

    it('returns false for different strings, different lengths, or empty values', () => {
      expect(serverMod.safeCompare('secret-token-123', 'secret-token-124')).toBe(false);
      expect(serverMod.safeCompare('short', 'longer-string')).toBe(false);
      expect(serverMod.safeCompare('', '')).toBe(false);
      expect(serverMod.safeCompare(null, 'abc')).toBe(false);
    });
  });

  describe('isAuthorized', () => {
    const opts = { apiKey: 'test-api-key-123', sessionToken: 'test-session-456' };

    it('fails closed when apiKey is empty', () => {
      const req = { headers: { 'x-api-key': '' } };
      expect(serverMod.isAuthorized(req, { apiKey: '', sessionToken: 'tok' })).toBe(false);
    });

    it('accepts valid Bearer token and X-API-KEY', () => {
      expect(serverMod.isAuthorized({ headers: { authorization: 'Bearer test-api-key-123' } }, opts)).toBe(true);
      expect(serverMod.isAuthorized({ headers: { 'x-api-key': 'test-api-key-123' } }, opts)).toBe(true);
    });

    it('rejects invalid credentials', () => {
      expect(serverMod.isAuthorized({ headers: { authorization: 'Bearer wrong' } }, opts)).toBe(false);
      expect(serverMod.isAuthorized({ headers: { 'x-api-key': 'default_secret_key_change_me' } }, opts)).toBe(false);
      expect(serverMod.isAuthorized({ headers: {} }, opts)).toBe(false);
    });

    it('enforces CSRF header for cookie-authenticated state-changing requests', () => {
      const cookieReq = { headers: { cookie: `${serverMod.SESSION_COOKIE_NAME}=test-session-456` } };
      expect(serverMod.isAuthorized(cookieReq, { ...opts, requireCsrfHeader: false })).toBe(true);
      expect(serverMod.isAuthorized(cookieReq, { ...opts, requireCsrfHeader: true })).toBe(false);

      const csrfReq = {
        headers: {
          cookie: `${serverMod.SESSION_COOKIE_NAME}=test-session-456`,
          'x-requested-with': 'VaultPKI-Dashboard',
        },
      };
      expect(serverMod.isAuthorized(csrfReq, { ...opts, requireCsrfHeader: true })).toBe(true);
    });
  });

  describe('resolveStaticPath (CWE-22 Path Traversal Protection)', () => {
    const baseDir = path.resolve('/tmp/vaultpki-public');

    it('resolves valid paths within safeBase', () => {
      expect(serverMod.resolveStaticPath('/', baseDir)).toBe(path.join(baseDir, 'index.html'));
      expect(serverMod.resolveStaticPath('/app.js', baseDir)).toBe(path.join(baseDir, 'app.js'));
    });

    it('blocks directory traversal, encoded traversal, sibling prefix bypass, and null bytes', () => {
      expect(serverMod.resolveStaticPath('/../server.js', baseDir)).toBeNull();
      expect(serverMod.resolveStaticPath('/%2e%2e/server.js', baseDir)).toBeNull();
      expect(serverMod.resolveStaticPath('/../vaultpki-public_secret/key.txt', baseDir)).toBeNull();
      expect(serverMod.resolveStaticPath('/index.html%00.png', baseDir)).toBeNull();
    });
  });

  describe('HTTP Server Security Enforcement', () => {
    let server;
    let baseUrl;
    let tmpSignalFile;
    const testApiKey = 'unit-test-api-key-9876543210';
    const testSessionToken = 'unit-test-session-0123456789';

    beforeAll(async () => {
      tmpSignalFile = path.join(os.tmpdir(), `vaultpki-signal-${Date.now()}.txt`);
      server = serverMod.createAppServer({
        apiKey: testApiKey,
        sessionToken: testSessionToken,
        signalFile: tmpSignalFile,
        certPath: path.join(os.tmpdir(), 'nonexistent-cert.crt'),
      });
      await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
      const { port } = server.address();
      baseUrl = `http://127.0.0.1:${port}`;
    });

    afterAll(async () => {
      await new Promise((resolve) => server.close(resolve));
      if (fs.existsSync(tmpSignalFile)) {
        fs.unlinkSync(tmpSignalFile);
      }
    });

    it('returns security headers and HttpOnly SameSite=Strict cookie on index page', async () => {
      const res = await fetch(`${baseUrl}/`);
      expect(res.status).toBe(200);
      expect(res.headers.get('x-content-type-options')).toBe('nosniff');
      expect(res.headers.get('x-frame-options')).toBe('DENY');
      expect(res.headers.get('referrer-policy')).toBe('no-referrer');
      expect(res.headers.get('content-security-policy')).toContain("script-src 'self'");
      const setCookie = res.headers.get('set-cookie') || '';
      expect(setCookie).toContain(`${serverMod.SESSION_COOKIE_NAME}=${testSessionToken}`);
      expect(setCookie).toContain('HttpOnly');
      expect(setCookie).toContain('SameSite=Strict');
    });

    it('rejects unauthenticated requests to /api/status, /api/rotate, and /api/stream', async () => {
      const statusRes = await fetch(`${baseUrl}/api/status`);
      expect(statusRes.status).toBe(401);

      const rotateRes = await fetch(`${baseUrl}/api/rotate`, { method: 'POST' });
      expect(rotateRes.status).toBe(401);

      const streamRes = await fetch(`${baseUrl}/api/stream`);
      expect(streamRes.status).toBe(401);
    });

    it('allows authenticated /api/status and /api/rotate and blocks untrusted CORS origins', async () => {
      const statusRes = await fetch(`${baseUrl}/api/status`, {
        headers: {
          Authorization: `Bearer ${testApiKey}`,
          Origin: 'https://evil.example.com',
        },
      });
      expect(statusRes.status).toBe(200);
      expect(statusRes.headers.get('access-control-allow-origin')).toBeNull();

      const rotateRes = await fetch(`${baseUrl}/api/rotate`, {
        method: 'POST',
        headers: {
          Cookie: `${serverMod.SESSION_COOKIE_NAME}=${testSessionToken}`,
          'X-Requested-With': 'VaultPKI-Dashboard',
        },
      });
      expect(rotateRes.status).toBe(200);
      expect(fs.readFileSync(tmpSignalFile, 'utf8')).toBe('RESTART');
    });
  });

  describe('Worker Signal Validation (ADR-012)', () => {
    it('accepts only rigid RESTART signal token', () => {
      expect(workerMod.isValidRestartSignal('RESTART')).toBe(true);
      expect(workerMod.isValidRestartSignal('RESTART\n')).toBe(true);
      expect(workerMod.isValidRestartSignal('')).toBe(false);
      expect(workerMod.isValidRestartSignal('RESTART; rm -rf /')).toBe(false);
      expect(workerMod.isValidRestartSignal('STOP')).toBe(false);
    });

    it('invokes restart only on valid signal and clears invalid payloads', () => {
      const restartSpy = vi.fn();
      const writeSpy = vi.fn();

      const mockFsInvalid = {
        existsSync: vi.fn().mockReturnValue(true),
        readFileSync: vi.fn().mockReturnValue('INJECTED_COMMAND'),
        writeFileSync: writeSpy,
      };
      expect(workerMod.processSignalFile('/tmp/sig', { fs: mockFsInvalid, restartVaultAgent: restartSpy })).toBe(false);
      expect(restartSpy).not.toHaveBeenCalled();
      expect(writeSpy).toHaveBeenCalledWith('/tmp/sig', '', { mode: 0o600 });

      const mockFsValid = {
        existsSync: vi.fn().mockReturnValue(true),
        readFileSync: vi.fn().mockReturnValue('RESTART'),
        writeFileSync: vi.fn(),
      };
      expect(workerMod.processSignalFile('/tmp/sig', { fs: mockFsValid, restartVaultAgent: restartSpy })).toBe(true);
      expect(restartSpy).toHaveBeenCalledTimes(1);
    });
  });
});
