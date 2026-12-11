let certsData = [];
let rotationHistory = [];
let rootKeyStatus = null;
let controlState = null;
let lastJobStatus = 'idle';
let expirationTime = null;
let timerInterval = null;

// Progress circle configurations
const circle = document.getElementById('progress-circle');
const radius = circle.r.baseVal.value;
const circumference = radius * 2 * Math.PI;

circle.style.strokeDasharray = `${circumference} ${circumference}`;
circle.style.strokeDashoffset = `${circumference}`;

function setProgress(percent) {
  const offset = circumference - (percent / 100) * circumference;
  circle.style.strokeDashoffset = offset;
}

// Format date to local readable format
function formatDate(dateStr) {
  if (!dateStr) return '--';
  const d = new Date(dateStr);
  return d.toLocaleTimeString() + ' ' + d.toLocaleDateString();
}

// Shorten serial number
function formatSerial(serial) {
  if (!serial) return '--';
  return serial.substring(0, 8) + '...' + serial.substring(serial.length - 8);
}

// Expand/Collapse Details
function toggleDetails(id) {
  const details = document.getElementById(id);
  details.classList.toggle('expanded');
}

// Show toast notification
function showToast(message) {
  const toast = document.getElementById('toast');
  const toastText = toast?.querySelector('.toast-text');
  if (toastText && message) {
    toastText.textContent = message;
  }
  toast.classList.add('show');
  setTimeout(() => {
    toast.classList.remove('show');
  }, 4000);
}

function setServicePill(dotId, stateId, statusText, mode) {
  const dot = document.getElementById(dotId);
  const state = document.getElementById(stateId);
  if (dot) {
    dot.classList.remove('online', 'offline', 'warn');
    dot.classList.add(mode);
  }
  if (state) {
    state.textContent = statusText;
  }
}

function renderControlPanel(state) {
  const bridgeBadge = document.getElementById('bridge-status-badge');
  const btnResume = document.getElementById('btn-resume-hsm');
  const btnLeaf = document.getElementById('btn-toggle-leaf');
  const btnInt = document.getElementById('btn-toggle-int');
  const btnHsmKey = document.getElementById('btn-hsm-key-change');
  const jobBadge = document.getElementById('job-status-badge');
  const jobBanner = document.getElementById('job-banner');
  const logOut = document.getElementById('job-log-output');

  if (!state || !state.bridgeAvailable) {
    if (bridgeBadge) bridgeBadge.textContent = 'Host Bridge Offline (Read-Only Monitor)';
    [btnResume, btnLeaf, btnInt, btnHsmKey].forEach((b) => { if (b) b.disabled = true; });
    return;
  }

  if (bridgeBadge) bridgeBadge.textContent = 'Host Bridge Connected';

  const hsm = state.hsm || {};
  const containers = state.containers || {};
  const job = state.job || {};
  const busy = Boolean(job.running);

  // 1. Live Identiv SmartCard-HSM presence
  const hsmInserted = Boolean(hsm.hsmInserted);
  if (hsmInserted) {
    const retriesTxt = typeof hsm.pinTriesLeft === 'number' ? ` · ${hsm.pinTriesLeft} PIN tries` : '';
    const serialTxt = hsm.tokenSerial ? `S/N ${hsm.tokenSerial}` : 'Token Inserted';
    setServicePill('svc-hsm-dot', 'svc-hsm-state', `INSERTED (${serialTxt}${retriesTxt})`, 'online');
  } else {
    setServicePill('svc-hsm-dot', 'svc-hsm-state', 'UNPLUGGED (AIR-GAPPED)', 'offline');
  }

  // 2. Container states
  const vaultRunning = containers.vault === 'running';
  const agentRunning = containers.agent === 'running';
  const nginxRunning = containers.nginx === 'running';
  const leafRunning = agentRunning && nginxRunning;

  setServicePill('svc-vault-dot', 'svc-vault-state', vaultRunning ? 'RUNNING' : (containers.vault || 'STOPPED').toUpperCase(), vaultRunning ? 'online' : 'offline');
  setServicePill('svc-agent-dot', 'svc-agent-state', agentRunning ? 'RUNNING' : (containers.agent || 'STOPPED').toUpperCase(), agentRunning ? 'online' : 'offline');
  setServicePill('svc-nginx-dot', 'svc-nginx-state', nginxRunning ? 'RUNNING' : (containers.nginx || 'STOPPED').toUpperCase(), nginxRunning ? 'online' : 'offline');

  // Update PKI Trust Chain Hierarchy node online/offline visual states
  const updateChainNodeState = (cardId, badgeId, online, onlineText, offlineText) => {
    const card = document.getElementById(cardId);
    const badge = document.getElementById(badgeId);
    if (card) {
      card.classList.toggle('node-online', online);
      card.classList.toggle('node-offline', !online);
    }
    if (badge) {
      badge.classList.toggle('hsm-online', online);
      badge.classList.toggle('hsm-offline', !online);
      badge.textContent = online ? onlineText : offlineText;
    }
  };
  updateChainNodeState('int-ca-card', 'int-status-badge', vaultRunning, 'ONLINE', 'OFFLINE');
  updateChainNodeState('leaf-cert-card', 'leaf-status-badge', leafRunning, 'ONLINE', nginxRunning ? 'ROTATION PAUSED' : 'OFFLINE');

  // 3. Day-2 buttons
  if (btnResume) {
    btnResume.disabled = busy;
    btnResume.textContent = vaultRunning
      ? '↻ Re-Unseal / Resume HSM-Backed Vault'
      : '▶ Start / Resume HSM-Backed Vault';
  }
  if (btnLeaf) {
    btnLeaf.disabled = busy;
    btnLeaf.dataset.action = leafRunning ? 'stop-leaf' : 'start-leaf';
    btnLeaf.textContent = leafRunning ? '⏹ Stop Leaf Rotation Demo' : '▶ Start Leaf Rotation Demo';
    btnLeaf.classList.toggle('btn-warning', leafRunning);
    btnLeaf.classList.toggle('btn-primary', !leafRunning);
  }
  if (btnInt) {
    btnInt.disabled = busy;
    btnInt.dataset.action = vaultRunning ? 'stop-intermediate' : 'start-intermediate';
    btnInt.textContent = vaultRunning ? '⏹ Stop Intermediate CA' : '▶ Start Intermediate CA';
    btnInt.classList.toggle('btn-danger', vaultRunning);
    btnInt.classList.toggle('btn-primary', !vaultRunning);
  }

  // 4. Day-1 Offline Root CA Key-Change Button (reacts live to HSM insertion!)
  if (btnHsmKey) {
    btnHsmKey.disabled = busy || !hsmInserted;
    btnHsmKey.classList.remove('btn-hsm-locked', 'btn-hsm-ready');
    if (hsmInserted) {
      btnHsmKey.classList.add('btn-hsm-ready');
      btnHsmKey.textContent = '🔐 HSM Detected — Change Offline Root / SubCA Key (PIN)';
      btnHsmKey.title = 'Identiv SmartCard-HSM detected! Click to enter PIN and perform key-change ceremony.';
    } else {
      btnHsmKey.classList.add('btn-hsm-locked');
      btnHsmKey.textContent = '🔒 Insert Identiv HSM Token to Change Offline Root Key';
      btnHsmKey.title = 'Insert your physical Identiv SmartCard-HSM token to enable.';
    }
  }

  // 5. Ceremony Console & Job Status
  if (jobBadge) {
    const st = job.status || 'idle';
    jobBadge.textContent = st.toUpperCase();
    jobBadge.className = `job-badge ${st}`;
  }
  if (jobBanner) {
    if (job.message && (job.status === 'completed' || job.status === 'failed')) {
      jobBanner.textContent = job.message;
      jobBanner.className = `job-banner ${job.status}`;
    } else {
      jobBanner.className = 'job-banner hidden';
    }
  }
  if (logOut && Array.isArray(job.logs) && job.logs.length > 0) {
    logOut.textContent = job.logs.join('\n');
    logOut.scrollTop = logOut.scrollHeight;
  }

  // Refresh dashboard cert chain when a ceremony/start action finishes
  if (lastJobStatus === 'running' && job.status === 'completed') {
    showToast(job.message || 'Operation completed!');
    loadStatus();
    refreshHsmStatus();
  }
  lastJobStatus = job.status || 'idle';
}

async function refreshControlState() {
  try {
    const res = await fetch('/api/control/state', {
      credentials: 'same-origin',
      headers: { 'X-Requested-With': 'VaultPKI-Dashboard' },
    });
    if (res.ok) {
      controlState = await res.json();
      renderControlPanel(controlState);
    }
  } catch (err) {
    console.error('Error refreshing control state:', err);
  }
}

async function sendControlAction(action, extra = {}) {
  try {
    const res = await fetch('/api/control/action', {
      method: 'POST',
      credentials: 'same-origin',
      headers: {
        'Content-Type': 'application/json',
        'X-Requested-With': 'VaultPKI-Dashboard',
      },
      body: JSON.stringify({ action, ...extra }),
    });
    const data = await res.json();
    if (!res.ok || !data.success) {
      showToast(data.error || `Action '${action}' failed`);
      return { ok: false, error: data.error || 'Action failed' };
    }
    refreshControlState();
    return { ok: true, data };
  } catch (err) {
    showToast('Control action failed: ' + err.message);
    return { ok: false, error: err.message };
  }
}

function updateModalKeyLabelForMode() {
  const modeInput = document.querySelector('input[name="ceremony-mode"]:checked');
  const labelInput = document.getElementById('modal-key-label');
  if (!modeInput || !labelInput || !controlState) return;
  const mode = modeInput.value;
  if (mode === 'new-root') {
    labelInput.value = controlState.suggestedNewKeyLabel || 'vaultpki-demo-root-p384-v2';
  } else {
    const existing = (controlState.savedMeta && controlState.savedMeta.HSM_KEY_LABEL)
      || (controlState.hsm && controlState.hsm.keyLabels && controlState.hsm.keyLabels[0])
      || 'vaultpki-demo-root-p384';
    labelInput.value = existing;
  }
}

function openKeyChangeModal() {
  if (!controlState || !controlState.hsm || !controlState.hsm.hsmInserted) {
    showToast('Insert your physical Identiv SmartCard-HSM first.');
    return;
  }
  const modal = document.getElementById('key-change-modal');
  const hsm = controlState.hsm;
  document.getElementById('modal-hsm-reader').textContent = hsm.readerName || 'Detected';
  document.getElementById('modal-hsm-serial').textContent = hsm.tokenSerial || '--';
  document.getElementById('modal-hsm-retries').textContent =
    typeof hsm.pinTriesLeft === 'number' ? `${hsm.pinTriesLeft} tries left` : '--';
  document.getElementById('modal-hsm-keys').textContent =
    (hsm.keyLabels && hsm.keyLabels.length > 0) ? hsm.keyLabels.join(', ') : '(none)';
  document.getElementById('modal-hsm-pin').value = '';
  const errBox = document.getElementById('modal-error');
  if (errBox) {
    errBox.textContent = '';
    errBox.classList.add('hidden');
  }
  updateModalKeyLabelForMode();
  modal?.classList.remove('hidden');
  document.getElementById('modal-hsm-pin')?.focus();
}

function closeKeyChangeModal() {
  const modal = document.getElementById('key-change-modal');
  const pinInput = document.getElementById('modal-hsm-pin');
  if (pinInput) pinInput.value = '';
  modal?.classList.add('hidden');
}

async function submitKeyChangeCeremony() {
  const mode = document.querySelector('input[name="ceremony-mode"]:checked')?.value || 'new-root';
  const keyLabel = (document.getElementById('modal-key-label')?.value || '').trim();
  const pinInput = document.getElementById('modal-hsm-pin');
  const pin = pinInput ? pinInput.value : '';
  const errBox = document.getElementById('modal-error');

  if (!keyLabel) {
    if (errBox) { errBox.textContent = 'Please enter a valid HSM key label.'; errBox.classList.remove('hidden'); }
    return;
  }
  if (!pin) {
    if (errBox) { errBox.textContent = 'Please enter your SmartCard-HSM User PIN.'; errBox.classList.remove('hidden'); }
    return;
  }

  const submitBtn = document.getElementById('modal-submit-btn');
  if (submitBtn) submitBtn.disabled = true;

  const result = await sendControlAction('hsm-key-change', { mode, keyLabel, pin });
  if (pinInput) pinInput.value = '';
  if (submitBtn) submitBtn.disabled = false;

  if (!result.ok) {
    if (errBox) { errBox.textContent = result.error || 'Failed to start ceremony.'; errBox.classList.remove('hidden'); }
    return;
  }
  closeKeyChangeModal();
  showToast('Offline Root CA Key-Change Ceremony started...');
}

// Force a manual certificate rotation
async function triggerRotation() {
  const btn = document.getElementById('rotate-btn');
  const spinner = document.getElementById('btn-spinner');
  const text = document.getElementById('btn-text');

  btn.disabled = true;
  spinner.style.display = 'inline-block';
  text.textContent = ' Rotating...';

  try {
    const res = await fetch('/api/rotate', {
      method: 'POST',
      credentials: 'same-origin',
      headers: {
        'X-Requested-With': 'VaultPKI-Dashboard'
      }
    });
    const data = await res.json();
    if (!data.success) {
      console.error('Rotation trigger failed:', data.error);
      alert('Rotation failed: ' + data.error);
      btn.disabled = false;
      spinner.style.display = 'none';
      text.textContent = '⚡ Force Instant Rotation';
    }
  } catch (err) {
    console.error('Error triggering rotation:', err);
    alert('Error connecting to backend: ' + err.message);
    btn.disabled = false;
    spinner.style.display = 'none';
    text.textContent = '⚡ Force Instant Rotation';
  }
}

// Render Root Key / HSM Online-Offline indicator
function renderRootKeyStatus(status) {
  if (!status) return;
  const pill = document.getElementById('hsm-status-pill');
  const dot = document.getElementById('hsm-status-dot');
  const text = document.getElementById('hsm-status-text');
  const nodeBadge = document.getElementById('root-hsm-badge');
  const nodeDetail = document.getElementById('root-hsm-detail');

  const isOnline = Boolean(status.online);
  if (pill && dot && text) {
    pill.classList.remove('status-checking', 'status-online', 'status-offline');
    pill.classList.add(isOnline ? 'status-online' : 'status-offline');
    dot.classList.toggle('active', isOnline);
    text.textContent = status.label || (isOnline ? 'HSM Root Key: ONLINE' : 'HSM Root Key: OFFLINE');
    pill.title = `${status.detail || ''} (Click to re-check)`;
  }

  if (nodeBadge) {
    nodeBadge.classList.remove('hsm-online', 'hsm-offline');
    nodeBadge.classList.add(isOnline ? 'hsm-online' : 'hsm-offline');
    nodeBadge.textContent = isOnline
      ? (status.mode === 'external-hsm' ? 'HSM ONLINE' : 'ROOT ONLINE (INTERNAL)')
      : 'HSM OFFLINE (AIR-GAPPED)';
  }
  if (nodeDetail) {
    nodeDetail.textContent = status.detail || '';
  }
}

async function refreshHsmStatus() {
  const text = document.getElementById('hsm-status-text');
  if (text) text.textContent = 'Checking Root Key (HSM)...';
  try {
    const res = await fetch('/api/hsm-status', {
      credentials: 'same-origin',
      headers: { 'X-Requested-With': 'VaultPKI-Dashboard' },
    });
    if (res.ok) {
      rootKeyStatus = await res.json();
      renderRootKeyStatus(rootKeyStatus);
    }
  } catch (err) {
    console.error('Error checking HSM status:', err);
  }
}

// Extract clean Common Name (CN) from an X.509 Distinguished Name
function extractCN(subject) {
  if (!subject) return '--';
  const match = subject.match(/CN=([^,\n]+)/);
  return match ? match[1].trim() : subject.replace('CN=', '');
}

// Render dynamic elements
function renderDashboard() {
  renderRootKeyStatus(rootKeyStatus);
  if (!certsData || certsData.length === 0) return;

  // Find certs
  const leaf = certsData.find(c => c.type === 'Leaf (NGINX)');
  const intCA = certsData.find(c => c.type === 'Intermediate CA');
  const rootCA = certsData.find(c => c.type === 'Root CA');

  // Root CA Card
  if (rootCA) {
    document.getElementById('root-cn').textContent = extractCN(rootCA.subject);
    document.getElementById('root-serial').textContent = formatSerial(rootCA.serialNumber);
    document.getElementById('root-serial').title = rootCA.serialNumber;
    
    document.getElementById('root-detail-issuer').textContent = rootCA.issuer;
    document.getElementById('root-detail-algo').textContent = rootCA.algorithm || 'unknown';
    document.getElementById('root-detail-from').textContent = formatDate(rootCA.validFrom);
    document.getElementById('root-detail-to').textContent = formatDate(rootCA.validTo);
    document.getElementById('root-detail-fp').textContent = rootCA.fingerprint;
  }

  // Intermediate CA Card
  if (intCA) {
    document.getElementById('int-cn').textContent = extractCN(intCA.subject);
    document.getElementById('int-serial').textContent = formatSerial(intCA.serialNumber);
    document.getElementById('int-serial').title = intCA.serialNumber;
    
    document.getElementById('int-detail-issuer').textContent = intCA.issuer;
    document.getElementById('int-detail-algo').textContent = intCA.algorithm || 'unknown';
    document.getElementById('int-detail-from').textContent = formatDate(intCA.validFrom);
    document.getElementById('int-detail-to').textContent = formatDate(intCA.validTo);
    document.getElementById('int-detail-fp').textContent = intCA.fingerprint;
  }

  // Leaf Cert Card
  if (leaf) {
    document.getElementById('leaf-cn').textContent = extractCN(leaf.subject);
    document.getElementById('leaf-serial').textContent = formatSerial(leaf.serialNumber);
    document.getElementById('leaf-serial').title = leaf.serialNumber;
    document.getElementById('leaf-issuer').textContent = extractCN(leaf.issuer);
    
    document.getElementById('valid-from').textContent = formatDate(leaf.validFrom);
    document.getElementById('valid-to').textContent = formatDate(leaf.validTo);
    
    document.getElementById('leaf-detail-algo').textContent = leaf.algorithm || 'unknown';
    document.getElementById('leaf-detail-from').textContent = formatDate(leaf.validFrom);
    document.getElementById('leaf-detail-to').textContent = formatDate(leaf.validTo);
    document.getElementById('leaf-detail-fp').textContent = leaf.fingerprint;
    
    // Update Expiration Target
    expirationTime = new Date(leaf.validTo).getTime();
    startCountdown();
  }

  // Rotation Log History
  const logList = document.getElementById('log-list');
  const countSpan = document.getElementById('rotation-count');
  
  if (rotationHistory.length === 0) {
    logList.textContent = '';
    const placeholder = document.createElement('div');
    placeholder.className = 'log-placeholder';
    placeholder.textContent = 'Waiting for rotation events...';
    logList.appendChild(placeholder);
    countSpan.textContent = '0 rotations tracked';
  } else {
    // Explicitly sort descending by timestamp to ensure most recent is at the top
    const sortedHistory = [...rotationHistory].sort((a, b) => new Date(b.timestamp) - new Date(a.timestamp));
    countSpan.textContent = `${sortedHistory.length} rotation${sortedHistory.length > 1 ? 's' : ''} tracked`;
    logList.textContent = '';
    sortedHistory.forEach(log => {
      const time = new Date(log.timestamp).toLocaleTimeString();

      const item = document.createElement('div');
      item.className = 'log-item';

      const left = document.createElement('div');
      left.className = 'log-left';

      const badge = document.createElement('span');
      badge.className = 'log-icon-badge';
      badge.textContent = 'ROTATE';

      const timeSpan = document.createElement('span');
      timeSpan.className = 'log-time';
      timeSpan.textContent = time;

      left.appendChild(badge);
      left.appendChild(timeSpan);

      const serialDiv = document.createElement('div');
      serialDiv.className = 'log-serial';
      serialDiv.textContent = `Serial: ${formatSerial(log.serialNumber)}`;

      item.appendChild(left);
      item.appendChild(serialDiv);
      logList.appendChild(item);
    });
  }
}

// Countdown timer loop (updates every 100ms for smooth UI)
function startCountdown() {
  if (timerInterval) clearInterval(timerInterval);

  timerInterval = setInterval(() => {
    if (!expirationTime) return;

    const now = Date.now();
    const timeLeftMs = expirationTime - now;
    const timeLeftSec = Math.max(0, timeLeftMs / 1000);

    // Assume certificate TTL is 60 seconds (1 minute)
    const totalTTL = 60; 
    const percentage = Math.min(100, (timeLeftSec / totalTTL) * 100);

    // Update progress circle
    setProgress(percentage);

    // Update text
    const textVal = document.getElementById('countdown-val');
    if (timeLeftSec <= 0) {
      textVal.textContent = '0.00';
      textVal.style.color = 'var(--accent-red)';
      document.querySelector('.time-unit').textContent = 'ROTATING...';
    } else {
      textVal.textContent = timeLeftSec.toFixed(1);
      textVal.style.color = '';
      document.querySelector('.time-unit').textContent = 'sec remaining';
    }
  }, 100);
}

// Load initial status
async function loadStatus() {
  try {
    const res = await fetch('/api/status', {
      credentials: 'same-origin',
      headers: {
        'X-Requested-With': 'VaultPKI-Dashboard'
      }
    });
    const data = await res.json();
    certsData = data.certs;
    rotationHistory = data.history;
    rootKeyStatus = data.rootKeyStatus || null;
    renderDashboard();
    
    // Set stream status to active/connected
    document.querySelector('.system-status .status-indicator').classList.add('active');
    document.querySelector('.system-status .status-text').textContent = 'Connected to Live Stream';
  } catch (err) {
    console.error('Error loading initial status:', err);
    document.querySelector('.system-status .status-indicator').classList.remove('active');
    document.querySelector('.system-status .status-text').textContent = 'API Connection Error';
  }
}

// Subscribe to Live Events (SSE)
function connectSSE() {
  const eventSource = new EventSource('/api/stream');

  eventSource.onmessage = (event) => {
    try {
      const data = JSON.parse(event.data);
      if (data.type === 'hsm-status' && data.rootKeyStatus) {
        rootKeyStatus = data.rootKeyStatus;
        renderRootKeyStatus(rootKeyStatus);
        refreshControlState();
      } else if (data.type === 'rotation') {
        certsData = data.certs;
        rotationHistory = data.history;
        renderDashboard();
        showToast('Certificate Rotated Successfully!');
        
        // Visual feedback on rotate button loading reset
        const btn = document.getElementById('rotate-btn');
        const spinner = document.getElementById('btn-spinner');
        const text = document.getElementById('btn-text');
        btn.disabled = false;
        spinner.style.display = 'none';
        text.textContent = '⚡ Force Instant Rotation';
        
        // Brief visual flash on rotation
        const leafCard = document.getElementById('leaf-cert-card');
        leafCard.style.transform = 'scale(1.02)';
        leafCard.style.borderColor = 'var(--accent-green)';
        setTimeout(() => {
          leafCard.style.transform = '';
          leafCard.style.borderColor = '';
        }, 1000);
      }
    } catch (e) {
      console.error('Error parsing SSE event:', e);
    }
  };

  eventSource.onerror = (err) => {
    console.error('SSE connection failed. Retrying...', err);
    eventSource.close();
    setTimeout(connectSSE, 3000);
  };
}

// Dynamically adapt card columns and scrollable panel heights to viewport on reload & resize
function applyResponsiveLayout() {
  const root = document.documentElement;
  const w = window.innerWidth;
  const h = window.innerHeight;

  let cols = 3;
  if (w <= 820) cols = 1;
  else if (w <= 1280) cols = 2;

  const compact = h < 860 || w < 1100;
  document.body.classList.toggle('compact-layout', compact);

  const consoleMaxH = Math.max(96, Math.min(220, Math.round(h * 0.16)));
  const logMaxH = Math.max(160, Math.min(420, Math.round(h * 0.34)));

  root.style.setProperty('--grid-cols', String(cols));
  root.style.setProperty('--console-max-h', `${consoleMaxH}px`);
  root.style.setProperty('--log-max-h', `${logMaxH}px`);
}

// App Bootstrap
window.addEventListener('DOMContentLoaded', () => {
  applyResponsiveLayout();
  window.addEventListener('resize', applyResponsiveLayout);
  document.getElementById('root-ca-card')?.addEventListener('click', () => toggleDetails('root-details'));
  document.getElementById('int-ca-card')?.addEventListener('click', () => toggleDetails('int-details'));
  document.getElementById('leaf-cert-card')?.addEventListener('click', () => toggleDetails('leaf-details'));
  document.getElementById('rotate-btn')?.addEventListener('click', triggerRotation);
  document.getElementById('hsm-status-pill')?.addEventListener('click', () => {
    refreshHsmStatus();
    refreshControlState();
  });

  // Control Panel action bindings
  document.getElementById('btn-resume-hsm')?.addEventListener('click', () => sendControlAction('resume-hsm'));
  document.getElementById('btn-toggle-leaf')?.addEventListener('click', (e) => {
    const action = e.currentTarget.dataset.action || 'stop-leaf';
    sendControlAction(action);
  });
  document.getElementById('btn-toggle-int')?.addEventListener('click', (e) => {
    const action = e.currentTarget.dataset.action || 'stop-intermediate';
    sendControlAction(action);
  });
  document.getElementById('btn-hsm-key-change')?.addEventListener('click', openKeyChangeModal);
  document.getElementById('modal-close-btn')?.addEventListener('click', closeKeyChangeModal);
  document.getElementById('modal-cancel-btn')?.addEventListener('click', closeKeyChangeModal);
  document.getElementById('modal-submit-btn')?.addEventListener('click', submitKeyChangeCeremony);
  document.querySelectorAll('input[name="ceremony-mode"]').forEach((el) => {
    el.addEventListener('change', updateModalKeyLabelForMode);
  });

  loadStatus();
  refreshControlState();
  connectSSE();
  setInterval(refreshHsmStatus, 4000);
  setInterval(refreshControlState, 2000);
});
