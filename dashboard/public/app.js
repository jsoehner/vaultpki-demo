let certsData = [];
let rotationHistory = [];
let rootKeyStatus = null;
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
function showToast() {
  const toast = document.getElementById('toast');
  toast.classList.add('show');
  setTimeout(() => {
    toast.classList.remove('show');
  }, 4000);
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
      if (data.type === 'rotation') {
        certsData = data.certs;
        rotationHistory = data.history;
        renderDashboard();
        showToast();
        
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

// App Bootstrap
window.addEventListener('DOMContentLoaded', () => {
  document.getElementById('root-ca-card')?.addEventListener('click', () => toggleDetails('root-details'));
  document.getElementById('int-ca-card')?.addEventListener('click', () => toggleDetails('int-details'));
  document.getElementById('leaf-cert-card')?.addEventListener('click', () => toggleDetails('leaf-details'));
  document.getElementById('rotate-btn')?.addEventListener('click', triggerRotation);
  document.getElementById('hsm-status-pill')?.addEventListener('click', refreshHsmStatus);

  loadStatus();
  connectSSE();
  setInterval(refreshHsmStatus, 5000);
});
